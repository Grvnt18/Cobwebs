import Foundation

/// Pushes notifications to a Cobwebs-aware face, applying the user's
/// abbreviation table and alert settings.
public actor Notifier {
    public private(set) var settings: AlertSettings
    public private(set) var abbreviations: AppAbbreviations
    private let channel: ForgeChannel

    public init(
        channel: ForgeChannel,
        settings: AlertSettings = AlertSettings(),
        abbreviations: AppAbbreviations = AppAbbreviations()
    ) {
        self.channel = channel
        self.settings = settings
        self.abbreviations = abbreviations
    }

    /// Send one notification. `app` is the source ("Gmail", "Snapchat") and
    /// `who` the header's first words ("Indeed", "Dani").
    public func notify(
        app: String,
        who: String,
        tone: Int = 0,
        urgent: Bool = false
    ) async throws {
        let label = abbreviations.label(app: app, who: who)
        guard !label.isEmpty else { return }
        try await channel.send(.notification(label: label, tone: tone, urgent: urgent))
    }

    /// Push the whole settings block. Call after the user changes anything,
    /// and once on reconnect, since the watch holds settings only in RAM.
    public func applySettings() async throws {
        try await channel.apply(settings)
    }

    public func update(settings newValue: AlertSettings) async throws {
        settings = newValue
        try await applySettings()
    }

    public func update(abbreviations newValue: AppAbbreviations) {
        abbreviations = newValue
    }

    /// Preview a tone slot on the watch without storing a notification.
    public func testTone(slot: Int) async throws {
        try await channel.send(.testTone(slot: slot))
    }

    public func clearNotifications() async throws {
        try await channel.send(.clear)
    }

    /// The label that would be sent, for previewing in settings UI.
    public func preview(app: String, who: String) -> String {
        abbreviations.label(app: app, who: who)
    }
}
