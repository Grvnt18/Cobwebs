import XCTest
@testable import OlleeProtocol

final class ReassemblerTests: XCTestCase {

    func testSingleFrameInOnePiece() {
        var r = Reassembler()
        let frame = Frame(target: 0x5D, payload: Data("Forge A".utf8))
        XCTAssertEqual(r.ingest(frame.encoded()), [frame])
    }

    /// Notifications are MTU-sized and don't respect frame boundaries.
    func testFrameSplitAcrossNotifications() {
        var r = Reassembler()
        let frame = Frame(target: 0x61, payload: Data(repeating: 0xAB, count: 205))
        let encoded = frame.encoded()

        var collected: [Frame] = []
        for chunk in stride(from: 0, to: encoded.count, by: 20) {
            let end = min(chunk + 20, encoded.count)
            collected += r.ingest(encoded.subdata(in: chunk..<end))
        }
        XCTAssertEqual(collected, [frame])
    }

    func testTwoFramesInOneNotification() {
        var r = Reassembler()
        let first = Frame(target: 0x5D, payload: Data([0x01]))
        let second = Frame(target: 0x5F, payload: Data([0x01, 0x00]))
        XCTAssertEqual(r.ingest(first.encoded() + second.encoded()), [first, second])
    }

    func testByteAtATime() {
        var r = Reassembler()
        let frame = Frame(target: 0x59)
        let encoded = frame.encoded()

        var collected: [Frame] = []
        for byte in encoded {
            collected += r.ingest(Data([byte]))
        }
        XCTAssertEqual(collected, [frame])
    }

    func testImplausibleLengthResetsBuffer() {
        var r = Reassembler()
        XCTAssertEqual(r.ingest(Data([0xFF, 0xFF, 0x00, 0x00])), [])

        // The stream recovers for the next well-formed frame.
        let frame = Frame(target: 0x59)
        XCTAssertEqual(r.ingest(frame.encoded()), [frame])
    }

    func testPartialFrameYieldsNothing() {
        var r = Reassembler()
        let encoded = Frame(target: 0x5F, payload: Data([0x02, 0x03])).encoded()
        XCTAssertEqual(r.ingest(encoded.dropLast(2)), [])
    }
}
