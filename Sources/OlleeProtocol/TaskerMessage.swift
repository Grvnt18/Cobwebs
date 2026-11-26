import Foundation

/// Runtime messages for `SimpleNotifications.js`, which predates Cobwebs and
/// speaks its own protocol on the same Forge channel.
///
/// Documented in the OlleeTasker repository. Kept separate from `ForgeMessage`
/// so neither face has to care about the other's format.
public enum TaskerMessage: Equatable {
    /// Show a message, playing tone slot `tone` `repeats` times.
    /// `repeats` of 0 and 1 both play once.
    case notify(text: String, tone: Int, repeats: Int)
    /// Store a beep pattern in slot 0...4.
    case storePattern(slot: Int, pattern: String)
    /// Play a pattern once without storing it, as the tone editor's preview does.
    case previewPattern(String)

    public func encoded() -> Data {
        switch self {
        case let .notify(text, tone, repeats):
            let head = "OW\(clamp(tone, 0, 4))\(clamp(repeats, 0, 9))"
            let room = ForgeChannel.maxWriteBytes - head.count
            return Data((head + text.prefix(room)).utf8)
        case let .storePattern(slot, pattern):
            let head = "OWT|\(clamp(slot, 0, 4))"
            let room = ForgeChannel.maxWriteBytes - head.count
            return Data((head + pattern.prefix(room)).utf8)
        case let .previewPattern(pattern):
            let room = ForgeChannel.maxWriteBytes - 4
            return Data(("OWA|" + pattern.prefix(room)).utf8)
        }
    }

    private func clamp(_ value: Int, _ low: Int, _ high: Int) -> String {
        String(min(high, max(low, value)))
    }
}

extension ForgeChannel {
    /// Send a message in SimpleNotifications' format.
    public func send(_ message: TaskerMessage) async throws {
        let data = message.encoded()
        guard data.count <= ForgeChannel.maxWriteBytes else {
            throw OlleeError.forgeWriteTooLarge(bytes: data.count)
        }
        try await write(raw: data)
    }
}
