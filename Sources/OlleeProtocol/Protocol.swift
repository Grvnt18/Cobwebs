import Foundation

/// Service and characteristic UUIDs the watch exposes.
public enum OlleeUUID {
    /// Nordic UART: the system command channel, and the only install channel.
    public static let nusService = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nusRX      = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"  // phone -> watch
    public static let nusTX      = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"  // watch -> phone

    /// Forge data channel: reaches a face that is already running. Not an install path.
    public static let forgeService = "C6FB0001-A37D-40AC-89BE-887D25E1F5B3"
    public static let forgeRX      = "C6FB0002-A37D-40AC-89BE-887D25E1F5B3"
    public static let forgeTX      = "C6FB0003-A37D-40AC-89BE-887D25E1F5B3"
}

/// Request targets on the system command channel.
public enum Target {
    /// Probe. No answer means something else holds the link.
    public static let probe: UInt8      = 0x39
    /// Read a slot's face name.
    public static let readName: UInt8   = 0x3D
    /// Set a slot's face name. Payload: [slot, 20 ASCII bytes, space padded].
    public static let setName: UInt8    = 0x3E
    /// Read a slot's installed version. Reply payload: [major, minor].
    public static let readVersion: UInt8 = 0x3F
    /// Set a slot's version. Payload: [slot, major, minor].
    public static let setVersion: UInt8 = 0x40
    /// One script chunk.
    public static let chunk: UInt8      = 0x41
}

/// The watch's Forge slots.
///
/// The reference implementation names four, but on firmware 02.02.0000.01.13
/// slot 3 answers with error 5. Only A, B and C exist; `d` is kept so the
/// numbering matches the protocol, and `installable` is what the UI offers.
public enum Slot: UInt8, CaseIterable {
    case a = 0, b = 1, c = 2, d = 3

    public var label: String { "Forge \(String(describing: self).uppercased())" }

    /// Slots confirmed to exist on hardware.
    public static let installable: [Slot] = [.a, .b, .c]

    public var existsOnHardware: Bool { self != .d }
}

/// The watch answers an unsupported request on target 0x01 rather than
/// staying silent, with the offending target and a code.
public enum WatchError {
    public static let replyTarget: UInt8 = 0x01
    /// Known code. 5 means the request was out of range.
    public static let outOfRange: UInt8 = 5

    /// Decode an error reply payload into the target it refers to and its code.
    public static func parse(_ payload: Data) -> (target: UInt8, code: UInt8)? {
        guard payload.count >= 2 else { return nil }
        let bytes = [UInt8](payload)
        return (bytes[0], bytes[bytes.count - 1])
    }
}

public enum FaceLimits {
    /// Maximum minified script size, matching the emulator's own limit.
    public static let maxScriptBytes = 8158
    /// Script bytes per chunk frame.
    public static let chunkBytes = 200
    /// Face names are exactly this many ASCII bytes on the wire, space padded.
    public static let nameBytes = 20
}

public struct FaceVersion: Equatable, CustomStringConvertible {
    public var major: UInt8
    public var minor: UInt8

    public init(major: UInt8, minor: UInt8) {
        self.major = major
        self.minor = minor
    }

    /// The next version to install, bumping minor and rolling into major.
    /// Mirrors the reference implementation, which saturates major at 255.
    public func bumped() -> FaceVersion {
        if minor == 255 {
            // Saturate rather than wrapping: &+ turns 255 into 0.
            return FaceVersion(major: major == 255 ? 255 : major + 1, minor: 0)
        }
        return FaceVersion(major: major, minor: minor + 1)
    }

    public var description: String { "\(major).\(minor)" }
}

public struct SlotInfo: Equatable {
    public let slot: Slot
    public let name: String
    public let version: FaceVersion?

    public init(slot: Slot, name: String, version: FaceVersion?) {
        self.slot = slot
        self.name = name
        self.version = version
    }
}

public enum OlleeError: Error, Equatable {
    case notConnected
    case noReply(target: UInt8)
    case rejected(target: UInt8, reply: UInt8)
    case scriptEmpty
    case scriptTooLarge(bytes: Int)
    case nameNotASCII
    case installIncomplete
    case forgeWriteTooLarge(bytes: Int)
}

/// Encodes a face name as the wire format: exactly 20 ASCII bytes, space padded,
/// truncated if longer. Returns nil if the name contains non-ASCII characters.
public func encodeFaceName(_ name: String) -> Data? {
    guard let ascii = name.data(using: .ascii) else { return nil }
    var out = Data(repeating: 0x20, count: FaceLimits.nameBytes)
    for (i, byte) in ascii.prefix(FaceLimits.nameBytes).enumerated() {
        out[i] = byte
    }
    return out
}

/// Builds the payload for one script chunk.
///
///     [0]    slot
///     [1..2] chunk index (big endian)
///     [3..4] total script length (big endian)
///     [5...] up to 200 script bytes
public func chunkPayload(slot: Slot, index: Int, totalLength: Int, data: Data) -> Data {
    var out = Data(capacity: data.count + 5)
    // The slot, again. Name and version carry it too, but the watch files the
    // script by this byte alone: sending 0 here put a Forge C install's code
    // into Forge A, on hardware, on 3 December 2026.
    out.append(slot.rawValue)
    out.append(UInt8(truncatingIfNeeded: index >> 8))
    out.append(UInt8(truncatingIfNeeded: index))
    out.append(UInt8(truncatingIfNeeded: totalLength >> 8))
    out.append(UInt8(truncatingIfNeeded: totalLength))
    out.append(data)
    return out
}
