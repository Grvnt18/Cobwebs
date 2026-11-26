import Foundation

/// CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, no reflection, no final xor.
public func crc16CCITTFalse<C: Collection>(_ bytes: C) -> UInt16 where C.Element == UInt8 {
    var crc: UInt16 = 0xFFFF
    for byte in bytes {
        crc ^= UInt16(byte) << 8
        for _ in 0..<8 {
            crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
        }
    }
    return crc
}

/// One framed message on the watch's Nordic UART channel.
///
///     [0..1] length (big endian) = payload.count + 6
///     [2]    0xAA
///     [3]    0x55
///     [4..5] CRC-16/CCITT-FALSE over bytes[6...]
///     [6]    0x02  (command)
///     [7]    target
///     [8...] payload
public struct Frame: Equatable {
    public static let command: UInt8 = 0x02
    public static let magic0: UInt8 = 0xAA
    public static let magic1: UInt8 = 0x55

    /// Header bytes before the payload: length(2) + magic(2) + crc(2) + command(1) + target(1).
    public static let headerCount = 8
    /// Smallest and largest length-field value the watch accepts.
    public static let minLengthField = 6
    public static let maxLengthField = 600

    public let target: UInt8
    public let payload: Data

    public init(target: UInt8, payload: Data = Data()) {
        self.target = target
        self.payload = payload
    }

    /// The target the watch answers a request on: request target + 0x20.
    public var replyTarget: UInt8 { target &+ 0x20 }

    /// Serialise for writing to the NUS RX characteristic.
    public func encoded() -> Data {
        let lengthField = payload.count + Frame.minLengthField
        var out = Data(capacity: payload.count + Frame.headerCount)
        out.append(UInt8(truncatingIfNeeded: lengthField >> 8))
        out.append(UInt8(truncatingIfNeeded: lengthField))
        out.append(Frame.magic0)
        out.append(Frame.magic1)
        out.append(0)  // CRC placeholder, filled below
        out.append(0)
        out.append(Frame.command)
        out.append(target)
        out.append(payload)

        let crc = crc16CCITTFalse(out[6...])
        out[4] = UInt8(truncatingIfNeeded: crc >> 8)
        out[5] = UInt8(truncatingIfNeeded: crc)
        return out
    }

    /// Parse a single complete frame. Returns nil if the magic bytes or CRC don't check out.
    public static func parse(_ data: Data) -> Frame? {
        guard data.count >= headerCount else { return nil }
        let bytes = [UInt8](data)
        let lengthField = Int(bytes[0]) << 8 | Int(bytes[1])
        guard lengthField >= minLengthField, lengthField <= maxLengthField,
              bytes.count >= lengthField + 2,
              bytes[2] == magic0, bytes[3] == magic1
        else { return nil }

        let expected = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        guard crc16CCITTFalse(bytes[6..<(lengthField + 2)]) == expected else { return nil }

        let payload = Data(bytes[headerCount..<(lengthField + 2)])
        return Frame(target: bytes[7], payload: payload)
    }
}
