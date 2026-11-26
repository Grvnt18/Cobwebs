import XCTest
@testable import OlleeProtocol

final class FrameTests: XCTestCase {

    /// Vector from an independent implementation of the same protocol:
    /// target 0x2F ("name tag") with payload "Hello ".
    func testKnownVector() {
        let encoded = Frame(target: 0x2F, payload: Data("Hello ".utf8)).encoded()
        XCTAssertEqual([UInt8](encoded), [
            0x00, 0x0C, 0xAA, 0x55, 0xC0, 0xC2,
            0x02, 0x2F,
            0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x20
        ])
    }

    func testCRCIsCCITTFalse() {
        // Canonical check value for CRC-16/CCITT-FALSE over "123456789".
        XCTAssertEqual(crc16CCITTFalse(Data("123456789".utf8)), 0x29B1)
    }

    func testEmptyPayloadFrame() {
        let encoded = Frame(target: Target.probe).encoded()
        XCTAssertEqual([UInt8](encoded), [0x00, 0x06, 0xAA, 0x55, 0xDC, 0x17, 0x02, 0x39])
        XCTAssertEqual(encoded.count, Frame.headerCount)
    }

    func testLengthFieldCountsPayloadPlusSix() {
        for size in [0, 1, 20, 200, 205] {
            let encoded = Frame(target: Target.chunk, payload: Data(repeating: 0x5A, count: size)).encoded()
            let lengthField = Int(encoded[0]) << 8 | Int(encoded[1])
            XCTAssertEqual(lengthField, size + 6)
            XCTAssertEqual(encoded.count, size + Frame.headerCount)
        }
    }

    func testRoundTrip() {
        let original = Frame(target: 0x3F, payload: Data([0x01, 0x02, 0x03]))
        let parsed = Frame.parse(original.encoded())
        XCTAssertEqual(parsed, original)
    }

    func testReplyTargetIsRequestPlus0x20() {
        XCTAssertEqual(Frame(target: 0x3D).replyTarget, 0x5D)
        XCTAssertEqual(Frame(target: 0x3E).replyTarget, 0x5E)
        XCTAssertEqual(Frame(target: 0x3F).replyTarget, 0x5F)
        XCTAssertEqual(Frame(target: 0x40).replyTarget, 0x60)
        XCTAssertEqual(Frame(target: 0x41).replyTarget, 0x61)
    }

    func testParseRejectsBadCRC() {
        var corrupted = Frame(target: 0x3D, payload: Data([0x00])).encoded()
        corrupted[5] ^= 0xFF
        XCTAssertNil(Frame.parse(corrupted))
    }

    func testParseRejectsBadMagic() {
        var corrupted = Frame(target: 0x3D, payload: Data([0x00])).encoded()
        corrupted[2] = 0x00
        XCTAssertNil(Frame.parse(corrupted))
    }

    func testParseRejectsTruncated() {
        let encoded = Frame(target: 0x3D, payload: Data([0x00])).encoded()
        XCTAssertNil(Frame.parse(encoded.dropLast()))
    }
}
