#if canImport(AppIntents)
import AppIntents
import Foundation
import OlleeProtocol

/// Lets a Shortcuts automation push a notification to the watch.
///
/// The iOS "Message" personal automation trigger (Automation, Create Personal
/// Automation, Message) can run this on an incoming message. Set it to Run
/// Immediately and allow running when locked so it fires without a prompt.
///
/// The app must set `SendToOllee.notifier` during launch.
@available(iOS 16.0, macOS 13.0, *)
public struct SendToOllee: AppIntent {
    public static var title: LocalizedStringResource = "Send to Ollee"
    public static var description = IntentDescription(
        "Show a short app-and-sender label on the Ollee Watch."
    )

    /// Set by the app once its Bluetooth stack is up.
    public static var notifier: Notifier?

    @Parameter(title: "App", default: "Messages")
    public var app: String

    @Parameter(title: "From", default: "")
    public var who: String

    @Parameter(title: "Tone", default: 0, inclusiveRange: (0, 4))
    public var tone: Int

    @Parameter(title: "Urgent", default: false)
    public var urgent: Bool

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$app) from \(\.$who) on the Ollee")
    }

    @discardableResult
    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let notifier = SendToOllee.notifier else {
            throw SendToOlleeError.notReady
        }
        let label = await notifier.preview(app: app, who: who)
        try await notifier.notify(app: app, who: who, tone: tone, urgent: urgent)
        return .result(value: label)
    }
}

@available(iOS 16.0, macOS 13.0, *)
public enum SendToOlleeError: Error, CustomLocalizedStringResourceConvertible {
    case notReady

    public var localizedStringResource: LocalizedStringResource {
        "Cobwebs isn't connected to the watch yet."
    }
}
#endif
