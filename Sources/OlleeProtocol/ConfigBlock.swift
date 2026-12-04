import Foundation

/// The watch's settings, as the one packed block it actually is.
///
/// `0x32` reads it and `0x33` writes it whole, so changing one setting means
/// read, change a bit, write back. Writing a block you cached earlier would
/// silently revert everything changed on the watch since — which is why
/// `ConfigBlock` carries the time it was read and `ConfigWriter` refuses a
/// stale one.
public struct ConfigBlock: Equatable {
    public let bytes: [UInt8]
    /// When this block came off the watch.
    public let readAt: Date

    /// Observed on firmware 02.02.0000.01.13. Earlier firmware returned 15,
    /// so the length is checked rather than assumed.
    public static let observedLength = 17

    public init(bytes: [UInt8], readAt: Date) {
        self.bytes = bytes
        self.readAt = readAt
    }

    public init?(_ data: Data, readAt: Date) {
        guard !data.isEmpty else { return nil }
        self.init(bytes: [UInt8](data), readAt: readAt)
    }

    public var data: Data { Data(bytes) }

    public func bit(byte index: Int, mask: UInt8) -> Bool? {
        guard bytes.indices.contains(index) else { return nil }
        return bytes[index] & mask != 0
    }

    /// A copy with one bit changed. Returns nil if the byte is out of range,
    /// so a mapping made against a different firmware cannot corrupt a write.
    public func settingBit(byte index: Int, mask: UInt8, to value: Bool) -> ConfigBlock? {
        guard bytes.indices.contains(index) else { return nil }
        var copy = bytes
        copy[index] = value ? copy[index] | mask : copy[index] & ~mask
        return ConfigBlock(bytes: copy, readAt: readAt)
    }

    /// Byte and bit positions that differ, for mapping work.
    public func changes(from other: ConfigBlock) -> [(byte: Int, mask: UInt8)] {
        var out: [(Int, UInt8)] = []
        for index in 0..<min(bytes.count, other.bytes.count) {
            let diff = bytes[index] ^ other.bytes[index]
            guard diff != 0 else { continue }
            for bit in 0..<8 where diff >> bit & 1 == 1 {
                out.append((index, UInt8(1 << bit)))
            }
        }
        return out
    }
}

/// Where one boolean setting lives in the block.
public struct ConfigBit: Equatable {
    public let byte: Int
    public let mask: UInt8
    /// False until a diff on real hardware has shown this bit move.
    public let confirmed: Bool

    public init(byte: Int, mask: UInt8, confirmed: Bool = false) {
        self.byte = byte
        self.mask = mask
        self.confirmed = confirmed
    }
}

/// Which bit belongs to which setting.
///
/// Filled in by `ollee_probe.py plan` / `solve`: flip a different group of
/// settings each round, and each bit's signature across the rounds names it.
/// Everything here stays `confirmed: false` until a diff on hardware proves it.
public enum ConfigMap {
    /// Mapped on hardware, 1 December 2026, firmware 02.02.0000.01.13, by
    /// flipping a different group of settings in each of five rounds and
    /// matching each bit's signature. All 22 toggles resolved, and audio mute
    /// landed exactly where the research predicted.
    public static let bits: [String: ConfigBit] = [
        "nightModeDND":        ConfigBit(byte: 0, mask: 0x01, confirmed: true),
        "elBluetoothSafeMode": ConfigBit(byte: 0, mask: 0x02, confirmed: true),
        "screenSaver":         ConfigBit(byte: 0, mask: 0x08, confirmed: true),

        "backlightTilt":       ConfigBit(byte: 1, mask: 0x01, confirmed: true),
        "bluetoothChime":      ConfigBit(byte: 1, mask: 0x02, confirmed: true),
        "stepCountAccuracy":   ConfigBit(byte: 1, mask: 0x08, confirmed: true),
        "bluetoothTripleTap":  ConfigBit(byte: 1, mask: 0x20, confirmed: true),
        "favoriteGlance":      ConfigBit(byte: 1, mask: 0x40, confirmed: true),
        "alarmFlipSnooze":     ConfigBit(byte: 1, mask: 0x80, confirmed: true),

        "heartRateTilt":       ConfigBit(byte: 2, mask: 0x04, confirmed: true),
        "animations":          ConfigBit(byte: 2, mask: 0x08, confirmed: true),
        "holdForHome":         ConfigBit(byte: 2, mask: 0x10, confirmed: true),
        "bluetoothAlwaysOn":   ConfigBit(byte: 2, mask: 0x20, confirmed: true),
        "eventsCounter":       ConfigBit(byte: 2, mask: 0x40, confirmed: true),
        "eventsStopwatch":     ConfigBit(byte: 2, mask: 0x80, confirmed: true),

        "motion":              ConfigBit(byte: 3, mask: 0x01, confirmed: true),
        "faceTimeoutDisable":  ConfigBit(byte: 3, mask: 0x02, confirmed: true),
        "temperature":         ConfigBit(byte: 3, mask: 0x04, confirmed: true),
        "gestures":            ConfigBit(byte: 3, mask: 0x08, confirmed: true),
        "audioMute":           ConfigBit(byte: 3, mask: 0x10, confirmed: true),
        "stepCountChime":      ConfigBit(byte: 3, mask: 0x20, confirmed: true),
        "autoSleep":           ConfigBit(byte: 3, mask: 0x40, confirmed: true),
    ]

    /// Bits in the first four bytes that no toggle claimed. They are either
    /// unused or belong to something that is not a boolean.
    public static let unclaimedBits: [(byte: Int, mask: UInt8)] = [
        (0, 0x04), (0, 0x10), (0, 0x20), (0, 0x40), (0, 0x80),
        (1, 0x04), (1, 0x10),
        (2, 0x01), (2, 0x02),
    ]

    /// Bytes 4 onwards hold the pickers and times — nightly deep sleep, auto
    /// sleep period, time format, the LIGHT button, backlight brightness —
    /// none of which are mapped yet.
    public static let unmappedByteRange = 4..<ConfigBlock.observedLength

    public static func bit(for key: String) -> ConfigBit? { bits[key] }

    public static var confirmedCount: Int { bits.values.filter(\.confirmed).count }

    /// Settings Cobwebs could actually toggle today.
    public static var writableKeys: [String] {
        bits.filter(\.value.confirmed).keys.sorted()
    }
}

public enum ConfigError: Error, Equatable {
    /// The block was read too long ago to write back safely.
    case stale(age: TimeInterval)
    case unknownSetting(String)
    /// The mapping points outside the block this firmware returned.
    case outOfRange(key: String, byte: Int, blockLength: Int)
    case notConfirmed(String)
    /// The watch's block changed between reading and writing.
    case lengthMismatch(expected: Int, got: Int)
}

/// Builds a safe write of the settings block.
///
/// Every path forces read-modify-write on a block read moments ago.
public struct ConfigWriter {
    /// How old a block may be and still be written back. The watch can be
    /// changed from its own menus at any time, so this is deliberately short.
    public var maximumAge: TimeInterval
    /// Which bit belongs to which setting. Injectable so a different firmware
    /// can carry a different map without this type reaching for a global.
    public var map: [String: ConfigBit]

    public init(maximumAge: TimeInterval = 30, map: [String: ConfigBit] = ConfigMap.bits) {
        self.maximumAge = maximumAge
        self.map = map
    }

    /// The block to write for one changed setting, or why it cannot be done.
    public func block(
        changing key: String,
        to value: Bool,
        in block: ConfigBlock,
        now: Date = Date(),
        requireConfirmed: Bool = true
    ) -> Result<ConfigBlock, ConfigError> {
        let age = now.timeIntervalSince(block.readAt)
        guard age <= maximumAge else { return .failure(.stale(age: age)) }
        guard let position = map[key] else {
            return .failure(.unknownSetting(key))
        }
        if requireConfirmed && !position.confirmed {
            return .failure(.notConfirmed(key))
        }
        guard let updated = block.settingBit(byte: position.byte,
                                             mask: position.mask, to: value) else {
            return .failure(.outOfRange(key: key, byte: position.byte,
                                        blockLength: block.bytes.count))
        }
        return .success(updated)
    }

    /// How long to wait before reading back. On hardware a read straight after
    /// a write returned the old block even though the write had taken effect —
    /// the watch went silent as asked — so re-read after a pause, and retry.
    public static let readBackDelay: TimeInterval = 1.0
    public static let readBackAttempts = 5

    /// Check a write landed. The research is explicit that a write should be
    /// followed by a reread and a whole-payload comparison.
    public func verify(wrote intended: ConfigBlock, readBack: ConfigBlock)
        -> Result<Void, ConfigError> {
        guard intended.bytes.count == readBack.bytes.count else {
            return .failure(.lengthMismatch(expected: intended.bytes.count,
                                            got: readBack.bytes.count))
        }
        return intended.bytes == readBack.bytes ? .success(()) : .failure(
            .lengthMismatch(expected: intended.bytes.count, got: readBack.bytes.count)
        )
    }
}

/// The two settings-block commands.
public enum ConfigMessage: Equatable {
    case read
    case write(ConfigBlock)

    public var target: UInt8 {
        switch self {
        case .read: return 0x32
        case .write: return 0x33
        }
    }

    public var payload: Data {
        switch self {
        case .read: return Data()
        case let .write(block): return block.data
        }
    }

    public func frame() -> Frame {
        Frame(target: target, payload: payload)
    }
}
