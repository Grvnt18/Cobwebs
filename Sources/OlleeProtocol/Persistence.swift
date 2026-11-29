import Foundation

/// Reads and writes one Codable value as JSON in a file.
///
/// Deliberately tiny: the app needs somewhere to keep alert settings, the
/// abbreviation table and the pending-notification queue across launches, and
/// nothing here warrants a database.
public struct FileStore<Value: Codable> {
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// A store under Application Support, which is backed up and not purged
    /// the way Caches is.
    public static func inApplicationSupport(
        named name: String,
        fileManager: FileManager = .default
    ) throws -> FileStore<Value> {
        let base = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        ).appendingPathComponent("Cobwebs", isDirectory: true)
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        return FileStore(url: base.appendingPathComponent(name))
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    /// Writes atomically, so a crash mid-write cannot leave a half file that
    /// fails to decode on next launch.
    @discardableResult
    public func save(_ value: Value) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func saveRaw(_ data: Data) {
        try? data.write(to: url, options: .atomic)
    }

    public func loadRaw() -> Data? {
        try? Data(contentsOf: url)
    }

    public func delete() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// Everything the app remembers between launches.
public struct StoredPreferences: Codable, Equatable {
    public var alerts: StoredAlertSettings
    public var abbreviationsEnabled: Bool
    public var abbreviationOverrides: [String: String]
    /// Face id to the settings the user chose, so a reinstall keeps them.
    public var faceValues: [String: [String: StoredFaceValue]]
    public var lastConnectedPeripheral: String?

    public init(
        alerts: StoredAlertSettings = StoredAlertSettings(),
        abbreviationsEnabled: Bool = true,
        abbreviationOverrides: [String: String] = [:],
        faceValues: [String: [String: StoredFaceValue]] = [:],
        lastConnectedPeripheral: String? = nil
    ) {
        self.alerts = alerts
        self.abbreviationsEnabled = abbreviationsEnabled
        self.abbreviationOverrides = abbreviationOverrides
        self.faceValues = faceValues
        self.lastConnectedPeripheral = lastConnectedPeripheral
    }

    public var abbreviations: AppAbbreviations {
        AppAbbreviations(isEnabled: abbreviationsEnabled, overrides: abbreviationOverrides)
    }
}

/// `AlertSettings` in a form that survives a round trip through JSON.
public struct StoredAlertSettings: Codable, Equatable {
    public var tones: [String]
    public var cycles: Int
    public var ledFlashes: Int
    public var ledFlashLength: Int
    public var autoReturnCycles: Int
    public var scrollStep: Int
    public var soundBeforeDisplay: Bool

    public init(_ settings: AlertSettings = AlertSettings()) {
        tones = settings.tones.map { $0.encoded() }
        cycles = settings.cycles
        ledFlashes = settings.ledFlashes
        ledFlashLength = settings.ledFlashLength
        autoReturnCycles = settings.autoReturnCycles
        scrollStep = settings.scrollStep
        soundBeforeDisplay = settings.soundBeforeDisplay
    }

    public var settings: AlertSettings {
        AlertSettings(
            tones: tones.map { TonePattern.parse($0) },
            cycles: cycles,
            ledFlashes: ledFlashes,
            ledFlashLength: ledFlashLength,
            autoReturnCycles: autoReturnCycles,
            scrollStep: scrollStep,
            soundBeforeDisplay: soundBeforeDisplay
        )
    }
}

/// `FaceValue` as something Codable.
public enum StoredFaceValue: Codable, Equatable {
    case integer(Int)
    case decimal(Double)
    case boolean(Bool)
    case text(String)

    public init(_ value: FaceValue) {
        switch value {
        case let .integer(n): self = .integer(n)
        case let .decimal(d): self = .decimal(d)
        case let .boolean(b): self = .boolean(b)
        case let .text(s): self = .text(s)
        }
    }

    public var value: FaceValue {
        switch self {
        case let .integer(n): return .integer(n)
        case let .decimal(d): return .decimal(d)
        case let .boolean(b): return .boolean(b)
        case let .text(s): return .text(s)
        }
    }
}
