import XCTest
@testable import OlleeProtocol

final class PayloadTests: XCTestCase {

    func testFaceNameIsPaddedToTwenty() {
        let encoded = encodeFaceName("Dice")
        XCTAssertEqual(encoded?.count, 20)
        XCTAssertEqual(encoded, Data("Dice".utf8) + Data(repeating: 0x20, count: 16))
    }

    func testFaceNameIsTruncatedAtTwenty() {
        let encoded = encodeFaceName("A really long face name here")
        XCTAssertEqual(encoded?.count, 20)
        XCTAssertEqual(encoded, Data("A really long face n".utf8))
    }

    func testFaceNameRejectsNonASCII() {
        XCTAssertNil(encodeFaceName("café"))
    }

    func testVersionBump() {
        XCTAssertEqual(FaceVersion(major: 1, minor: 0).bumped(), FaceVersion(major: 1, minor: 1))
        XCTAssertEqual(FaceVersion(major: 1, minor: 255).bumped(), FaceVersion(major: 2, minor: 0))
        XCTAssertEqual(FaceVersion(major: 255, minor: 255).bumped(), FaceVersion(major: 255, minor: 0))
    }

    func testChunkPayloadLayout() {
        let payload = chunkPayload(slot: .c, index: 3, totalLength: 1000,
                                   data: Data([0xDE, 0xAD]))
        XCTAssertEqual([UInt8](payload), [
            0x02,              // slot C
            0x00, 0x03,        // index, big endian
            0x03, 0xE8,        // total length 1000, big endian
            0xDE, 0xAD
        ])
    }

    func testChunkCountMatchesScriptSize() {
        // 8158 bytes at 200 per chunk is 41 chunks, the last one partial.
        let chunks = (FaceLimits.maxScriptBytes + FaceLimits.chunkBytes - 1) / FaceLimits.chunkBytes
        XCTAssertEqual(chunks, 41)
    }

    func testSlotLabels() {
        XCTAssertEqual(Slot.allCases.map(\.label), ["Forge A", "Forge B", "Forge C", "Forge D"])
        XCTAssertEqual(Slot.c.rawValue, 2)
    }

    /// Hardware answered error 5 for slot 3, so only three slots are real.
    func testOnlyThreeSlotsExistOnHardware() {
        XCTAssertEqual(Slot.installable, [.a, .b, .c])
        XCTAssertFalse(Slot.d.existsOnHardware)
        XCTAssertTrue(Slot.a.existsOnHardware)
    }

    /// 02 01 3D 00 00 00 05 — "slot 3's name" refused, out of range.
    func testErrorReplyDecoding() {
        let decoded = WatchError.parse(Data([0x3D, 0x00, 0x00, 0x00, 0x05]))
        XCTAssertEqual(decoded?.target, 0x3D)
        XCTAssertEqual(decoded?.code, WatchError.outOfRange)
        XCTAssertNil(WatchError.parse(Data([0x3D])))
    }
}
