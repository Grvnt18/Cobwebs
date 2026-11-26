import Foundation

/// The Forge data channel: a byte pipe to a face that is already running.
///
/// Unlike the Nordic UART command channel this is *not* framed — no length
/// prefix, no CRC. Each write arrives as exactly one `ble_rx(data)` call on the
/// watch, so a message must fit in a single write. Do not reuse `Frame` here.
public protocol ForgeTransport: AnyObject, Sendable {
    /// Write to the Forge RX characteristic (`C6FB0002`). At most 20 bytes.
    func writeForge(_ data: Data) async throws
}

/// One message to a Cobwebs-aware face.
///
/// The wire format is documented in `Faces/Notifications.js`.
public enum ForgeMessage: Equatable {
    /// A notification: label text, tone slot 0...4, and whether to alert harder.
    case notification(label: String, tone: Int, urgent: Bool)
    /// Store a beep pattern in a tone slot.
    case tonePattern(slot: Int, pattern: String)
    /// Alert cycles per notification, 0...9.
    case cycles(Int)
    /// LED flashes per cycle 0...9, and flash length 1...9 in 50 ms units.
    case led(flashes: Int, length: Int)
    /// Cycles before the face returns to its idle view. 0 keeps the label up.
    case autoReturn(Int)
    /// Scroll step, 1...9 in 50 ms units.
    case scrollStep(Int)
    /// When `soundFirst` is true the beeps finish before the LED flashes and
    /// the label is revealed.
    case playbackOrder(soundFirst: Bool)
    /// Play a tone slot now without storing a notification.
    case testTone(slot: Int)
    /// Clear the held notifications.
    case clear

    public func encoded() -> Data {
        switch self {
        case let .notification(label, tone, urgent):
            let head = "CN\(digit(tone, 0, 4))\(urgent ? "1" : "0")"
            return Data((head + label.prefix(ForgeChannel.labelBudget)).utf8)
        case let .tonePattern(slot, pattern):
            let room = ForgeChannel.maxWriteBytes - 4
            return Data("CSt\(digit(slot, 0, 4))\(pattern.prefix(room))".utf8)
        case let .cycles(n):
            return Data("CSr\(digit(n, 0, 9))".utf8)
        case let .led(flashes, length):
            return Data("CSl\(digit(flashes, 0, 9))\(digit(length, 1, 9))".utf8)
        case let .autoReturn(n):
            return Data("CSa\(digit(n, 0, 9))".utf8)
        case let .scrollStep(n):
            return Data("CSs\(digit(n, 1, 9))".utf8)
        case let .playbackOrder(soundFirst):
            return Data("CSo\(soundFirst ? "1" : "0")".utf8)
        case let .testTone(slot):
            return Data("CT\(digit(slot, 0, 4))".utf8)
        case .clear:
            return Data("CX".utf8)
        }
    }

    private func digit(_ value: Int, _ low: Int, _ high: Int) -> String {
        String(min(high, max(low, value)))
    }
}

/// Sends `ForgeMessage`s to the watch.
public struct ForgeChannel {
    /// The watch accepts at most this many bytes per write.
    public static let maxWriteBytes = 20
    /// Bytes left for label text after the 4-byte `CN` header.
    public static let labelBudget = 16

    private let transport: ForgeTransport

    public init(transport: ForgeTransport) {
        self.transport = transport
    }

    public func send(_ message: ForgeMessage) async throws {
        let data = message.encoded()
        guard data.count <= ForgeChannel.maxWriteBytes else {
            throw OlleeError.forgeWriteTooLarge(bytes: data.count)
        }
        try await write(raw: data)
    }

    /// Write bytes straight to the Forge characteristic. Used by the per-face
    /// message types; prefer `send(_:)` with a typed message.
    public func write(raw data: Data) async throws {
        try await transport.writeForge(data)
    }

    /// Push the whole settings block. Each setting is its own write.
    public func apply(_ settings: AlertSettings) async throws {
        for message in settings.messages() {
            try await send(message)
        }
    }
}
