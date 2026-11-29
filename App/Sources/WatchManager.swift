import Foundation
import SwiftUI
import OlleeProtocol
import OlleeBluetooth
import CobwebsIntents

/// Owns the link and everything hanging off it, and publishes enough state
/// for the UI to be honest about what is happening.
///
/// The watch disconnects after 3 minutes of silence whatever the settings say,
/// so this runs a keep-alive while the app is in front and deliberately lets
/// the link drop when it is not — iOS gives a backgrounded app no reliable
/// periodic wake-up, so holding the link open there is not possible. Anything
/// that arrives meanwhile is queued and flushed on reconnect.
@MainActor
final class WatchManager: ObservableObject {

    @Published private(set) var status: OlleeLink.State = .disconnected(reason: nil)
    @Published private(set) var slots: [SlotInfo] = []
    @Published private(set) var pendingCount = 0
    @Published private(set) var busy: String?
    @Published private(set) var lastMessage: String?
    @Published var preferences: StoredPreferences {
        didSet { preferencesStore?.save(preferences) }
    }
    @Published var themeKind: Theme.Kind {
        didSet { UserDefaults.standard.set(themeKind.rawValue, forKey: "theme") }
    }

    let link: OlleeLink
    private let session: WatchSession
    private let installer: FaceInstaller
    private let channel: ResilientForgeChannel
    private let queue: DeliveryQueue
    private let keepAlive: KeepAlive
    private let library: FaceLibrary
    private var preferencesStore: FileStore<StoredPreferences>?
    private var keepAliveTask: Task<Void, Never>?

    var isReady: Bool { status == .ready }

    init() {
        let link = OlleeLink(restoreIdentifier: "com.grvnt18.cobwebs.central")
        self.link = link
        self.session = WatchSession(transport: link)
        self.installer = FaceInstaller(session: session)

        // Faces ship flattened into the bundle, so catalogue paths like
        // "Faces/thirdparty/LittleBattery.js" resolve by file name.
        var bundled: [String: String] = [:]
        for name in ["Notifications", "Metronome", "CoinFlip",
                     "SimpleNotifications", "LittleBattery"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "js",
                                         subdirectory: "Faces")
                ?? Bundle.main.url(forResource: name, withExtension: "js"),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                bundled[name + ".js"] = text
            }
        }
        self.library = FaceLibrary(resolver: FlatFaceResolver(files: bundled))

        let preferencesStore = try? FileStore<StoredPreferences>
            .inApplicationSupport(named: "preferences.json")
        self.preferencesStore = preferencesStore
        let loaded = preferencesStore?.load() ?? StoredPreferences()
        self.preferences = loaded
        self.themeKind = Theme.Kind(
            rawValue: UserDefaults.standard.string(forKey: "theme") ?? ""
        ) ?? .lcd

        // The queue outlives the app being killed, so a notification that
        // arrived while the watch was away is still delivered later.
        let queueStore = try? FileStore<[QueuedMessage]>
            .inApplicationSupport(named: "pending.json")
        self.queue = DeliveryQueue(
            restoring: queueStore?.loadRaw(),
            persist: { data in queueStore?.saveRaw(data) }
        )

        let settings = loaded.alerts.settings
        self.channel = ResilientForgeChannel(
            transport: link,
            queue: queue,
            isReady: { [weak link] in link?.canSendNotifications ?? false },
            settingsOnReconnect: { settings.messages() }
        )

        self.keepAlive = KeepAlive(startingAt: Date()) { [weak session] in
            _ = try await session?.request(target: Target.probe, timeout: 4)
        }

        link.onStateChange = { [weak self] state in
            Task { @MainActor in self?.handle(state) }
        }

        SendToOllee.notifier = Notifier(
            channel: ForgeChannel(transport: link),
            settings: settings,
            abbreviations: loaded.abbreviations
        )
    }

    // MARK: - Lifecycle

    func connect() {
        lastMessage = nil
        link.connect()
    }

    func disconnect() {
        link.disconnect()
    }

    /// Called when the app comes to the front.
    func becameActive() {
        connect()
        startKeepAlive()
        Task { await flush() }
    }

    /// Called when the app goes behind. The keep-alive stops: iOS will not run
    /// it reliably, and pretending otherwise just burns battery.
    func becameInactive() {
        keepAliveTask?.cancel()
        keepAliveTask = nil
    }

    private func handle(_ state: OlleeLink.State) {
        status = state
        if state == .ready {
            lastMessage = nil
            Task {
                await flush()
                await refreshSlots()
            }
        }
    }

    private func startKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [keepAlive] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { return }
                await keepAlive.tickIfDue(at: Date())
            }
        }
    }

    // MARK: - Actions

    func refreshSlots() async {
        guard link.canInstallFaces else { return }
        busy = "Reading slots"
        defer { busy = nil }
        do {
            slots = try await installer.readAllSlots()
            await keepAlive.noteActivity(at: Date())
        } catch {
            lastMessage = "Could not read the slots: \(error)"
        }
    }

    func install(_ face: FaceDefinition, to slot: Slot) async {
        busy = "Installing \(face.name)"
        defer { busy = nil }
        do {
            let stored = preferences.faceValues[face.id] ?? [:]
            let values = stored.mapValues(\.value)
            let script = try library.script(for: face, values: values)
            _ = try await installer.install(
                script: Data(script.utf8), name: face.name, to: slot
            ) { [weak self] step in
                Task { @MainActor in self?.busy = Self.describe(step) }
            }
            await keepAlive.noteActivity(at: Date())
            lastMessage = "Installed \(face.name) to \(slot.label)"
            await refreshSlots()
        } catch {
            lastMessage = "Install failed: \(error)"
        }
    }

    func sendTestNotification(app: String, who: String) async {
        let label = preferences.abbreviations.label(app: app, who: who)
        let outcome = await channel.send(
            .notification(label: label, tone: 0, urgent: false)
        )
        switch outcome {
        case .sent:
            await keepAlive.noteActivity(at: Date())
            lastMessage = "Sent \"\(label)\""
        case let .queued(reason):
            lastMessage = "Queued \"\(label)\" — \(reason)"
        case let .rejected(reason):
            lastMessage = "Rejected: \(reason)"
        }
        pendingCount = await channel.pending
    }

    func applyAlertSettings() async {
        busy = "Applying settings"
        defer { busy = nil }
        let channelSettings = preferences.alerts.settings
        for message in channelSettings.messages() {
            _ = await channel.send(message)
        }
        await keepAlive.noteActivity(at: Date())
        lastMessage = "Alert settings sent"
    }

    func flush() async {
        let result = await channel.flush()
        pendingCount = result.remaining
        if result.sent > 0 {
            await keepAlive.noteActivity(at: Date())
            lastMessage = "Delivered \(result.sent) queued notification(s)"
        }
    }

    func discardQueue() async {
        await channel.discardPending()
        pendingCount = 0
    }

    var installableFaces: [FaceDefinition] { library.installableOffline }

    /// Catches a face left out of the bundle, which is otherwise only
    /// discovered when someone tries to install it.
    func bundleProblems() -> [String] {
        library.validateBundle().map { "\($0)" }
    }

    private static func describe(_ step: FaceInstaller.Progress) -> String {
        switch step {
        case .probing: return "Waking the watch"
        case .readingVersion: return "Reading the slot"
        case let .settingName(name): return "Naming it \(name)"
        case let .settingVersion(v): return "Version \(v)"
        case let .sending(percent): return "Sending \(percent)%"
        case let .done(v): return "Installed \(v)"
        }
    }
}

extension OlleeLink.State {
    var plainDescription: String {
        switch self {
        case .poweredOff: return "Bluetooth is off on this phone"
        case .unauthorized: return "Cobwebs is not allowed to use Bluetooth"
        case .scanning: return "Looking for the watch"
        case .connecting: return "Connecting"
        case .ready: return "Connected"
        case let .disconnected(reason): return reason ?? "Not connected"
        }
    }

    var isWorking: Bool {
        self == .scanning || self == .connecting
    }
}
