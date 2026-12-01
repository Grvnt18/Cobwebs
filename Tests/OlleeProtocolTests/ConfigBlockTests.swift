import XCTest
@testable import OlleeProtocol

final class ConfigBlockTests: XCTestCase {

    /// The block this watch actually returned.
    private let observed: [UInt8] = [
        0x00, 0x36, 0xfb, 0x25, 0x00, 0x00, 0x00, 0x78,
        0xff, 0x00, 0xff, 0x00, 0x00, 0x00, 0x00, 0x58, 0x00,
    ]
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func block(_ bytes: [UInt8]? = nil, age: TimeInterval = 0) -> ConfigBlock {
        ConfigBlock(bytes: bytes ?? observed, readAt: now.addingTimeInterval(-age))
    }

    func testTheObservedBlockIsSeventeenBytes() {
        XCTAssertEqual(observed.count, ConfigBlock.observedLength)
        XCTAssertEqual(block().data.count, 17)
    }

    func testReadingABit() {
        // Byte 3 was 0x25 with audio mute off, so bit 0x10 should be clear.
        XCTAssertEqual(block().bit(byte: 3, mask: 0x10), false)
        XCTAssertEqual(block().bit(byte: 3, mask: 0x01), true)
        XCTAssertNil(block().bit(byte: 99, mask: 0x01), "out of range reads as nil")
    }

    func testSettingABitLeavesEverythingElseAlone() {
        let changed = block().settingBit(byte: 3, mask: 0x10, to: true)!
        XCTAssertEqual(changed.bytes[3], 0x35)
        XCTAssertEqual(changed.bytes.enumerated().filter { $0.offset != 3 }.map(\.element),
                       observed.enumerated().filter { $0.offset != 3 }.map(\.element))
    }

    func testClearingABitIsIdempotent() {
        let once = block().settingBit(byte: 3, mask: 0x10, to: false)!
        XCTAssertEqual(once.bytes, observed, "already clear, so nothing moves")
    }

    /// A mapping made against 15-byte firmware must not write past the end.
    func testAnOutOfRangeByteRefusesRatherThanGrowing() {
        XCTAssertNil(block().settingBit(byte: 20, mask: 0x01, to: true))
    }

    func testChangesFindsEveryMovedBit() {
        var other = observed
        other[3] ^= 0x10
        other[15] ^= 0x81
        let found = block(other).changes(from: block())
        XCTAssertEqual(found.count, 3)
        XCTAssertTrue(found.contains { $0.byte == 3 && $0.mask == 0x10 })
        XCTAssertTrue(found.contains { $0.byte == 15 && $0.mask == 0x01 })
        XCTAssertTrue(found.contains { $0.byte == 15 && $0.mask == 0x80 })
    }

    func testMessageTargets() {
        XCTAssertEqual(ConfigMessage.read.target, 0x32)
        XCTAssertEqual(ConfigMessage.write(block()).target, 0x33)
        XCTAssertTrue(ConfigMessage.read.payload.isEmpty)
        XCTAssertEqual(ConfigMessage.write(block()).payload.count, 17)
        XCTAssertEqual(ConfigMessage.read.frame().replyTarget, 0x52)
        XCTAssertEqual(ConfigMessage.write(block()).frame().replyTarget, 0x53)
    }
}

final class ConfigWriterTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func block(age: TimeInterval = 0) -> ConfigBlock {
        ConfigBlock(bytes: Array(repeating: 0, count: 17),
                    readAt: now.addingTimeInterval(-age))
    }

    /// The whole point: a block read an hour ago would revert everything
    /// changed on the watch since.
    func testAStaleBlockIsRefused() {
        let result = ConfigWriter().block(changing: "audioMute", to: true,
                                          in: block(age: 120), now: now,
                                          requireConfirmed: false)
        guard case let .failure(.stale(age)) = result else {
            return XCTFail("expected a stale refusal, got \(result)")
        }
        XCTAssertEqual(age, 120, accuracy: 0.001)
    }

    func testAFreshBlockIsAccepted() {
        let result = ConfigWriter().block(changing: "audioMute", to: true,
                                          in: block(age: 5), now: now,
                                          requireConfirmed: false)
        guard case let .success(updated) = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(updated.bytes[3], 0x10)
    }

    /// The pickers and times are not in the map, so they cannot be written.
    func testAnUnmappedSettingIsRefused() {
        let result = ConfigWriter().block(changing: "timeFormat", to: true,
                                          in: block(), now: now)
        XCTAssertEqual(result, .failure(.unknownSetting("timeFormat")))
    }

    /// Nothing merely guessed at can be written either.
    func testAnUnconfirmedMappingIsRefusedByDefault() {
        let writer = ConfigWriter(map: ["guess": ConfigBit(byte: 0, mask: 0x01)])
        let result = writer.block(changing: "guess", to: true, in: block(), now: now)
        XCTAssertEqual(result, .failure(.notConfirmed("guess")))

        let forced = writer.block(changing: "guess", to: true, in: block(),
                                  now: now, requireConfirmed: false)
        guard case .success = forced else {
            return XCTFail("an unconfirmed bit should still be writable on request")
        }
    }

    /// A map from older firmware could point past the end of this block.
    func testAMappingPastTheEndOfTheBlockIsRefused() {
        let writer = ConfigWriter(map: ["far": ConfigBit(byte: 40, mask: 0x01, confirmed: true)])
        let result = writer.block(changing: "far", to: true, in: block(), now: now)
        XCTAssertEqual(result, .failure(.outOfRange(key: "far", byte: 40, blockLength: 17)))
    }

    func testVerifyComparesTheWholePayload() {
        let intended = ConfigBlock(bytes: [1, 2, 3], readAt: now)
        guard case .success = ConfigWriter().verify(wrote: intended, readBack: intended) else {
            return XCTFail("an identical read-back must verify")
        }

        let different = ConfigBlock(bytes: [1, 2, 4], readAt: now)
        guard case .failure = ConfigWriter().verify(wrote: intended, readBack: different) else {
            return XCTFail("a changed byte must fail verification")
        }
    }

    /// All 22 toggles were mapped on hardware.
    func testEveryToggleIsMapped() {
        XCTAssertEqual(ConfigMap.confirmedCount, 22)
        XCTAssertEqual(ConfigMap.writableKeys.count, 22)
    }

    /// A mapping key that is not a real setting would write a bit for nothing.
    func testEveryMappedKeyIsARealSetting() {
        for key in ConfigMap.bits.keys {
            XCTAssertNotNil(DeviceSettings.setting(key: key),
                            "\(key) is mapped but is not in DeviceSettings")
        }
    }

    /// Every boolean setting the app offers should now be writable.
    func testEveryBooleanSettingIsMapped() {
        let booleans = DeviceSettings.all.filter {
            if case .toggle = $0.kind { return true }
            return false
        }
        for setting in booleans {
            XCTAssertNotNil(ConfigMap.bit(for: setting.key),
                            "\(setting.key) has no bit")
        }
        XCTAssertEqual(booleans.count, 22)
    }

    /// Two settings sharing a bit would mean one silently changes the other.
    func testNoTwoSettingsShareABit() {
        var seen = Set<String>()
        for (key, bit) in ConfigMap.bits {
            let spot = "\(bit.byte):\(bit.mask)"
            XCTAssertFalse(seen.contains(spot), "\(key) collides at \(spot)")
            seen.insert(spot)
        }
    }

    func testMappedBitsStayInsideTheBlock() {
        for (key, bit) in ConfigMap.bits {
            XCTAssertLessThan(bit.byte, ConfigBlock.observedLength, "\(key)")
        }
    }

    /// Audio mute is now writable, so the writer should accept it.
    func testAConfirmedSettingCanBeWritten() {
        let fresh = ConfigBlock(bytes: Array(repeating: 0, count: 17), readAt: now)
        let result = ConfigWriter().block(changing: "audioMute", to: true,
                                          in: fresh, now: now)
        guard case let .success(updated) = result else {
            return XCTFail("expected success, got \(result)")
        }
        XCTAssertEqual(updated.bytes[3], 0x10)
    }
}
