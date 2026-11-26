import XCTest
@testable import OlleeProtocol

final class ForgeChannelTests: XCTestCase {

    private func text(_ message: ForgeMessage) -> String {
        String(data: message.encoded(), encoding: .ascii)!
    }

    func testNotificationEncoding() {
        XCTAssertEqual(text(.notification(label: "X Joe Rogan", tone: 0, urgent: false)),
                       "CN00X Joe Rogan")
        XCTAssertEqual(text(.notification(label: "SNAP Dani", tone: 3, urgent: true)),
                       "CN31SNAP Dani")
    }

    func testEveryMessageFitsOneWrite() {
        let messages: [ForgeMessage] = [
            .notification(label: "WWWWWWWWWWWWWWWWWWWW", tone: 9, urgent: true),
            .tonePattern(slot: 0, pattern: String(repeating: "g", count: 40)),
            .cycles(99), .led(flashes: 99, length: 99), .autoReturn(99),
            .scrollStep(0), .playbackOrder(soundFirst: true), .testTone(slot: 7), .clear
        ]
        for message in messages {
            XCTAssertLessThanOrEqual(message.encoded().count, ForgeChannel.maxWriteBytes,
                                     "\(message) overflows a write")
        }
    }

    func testDigitsAreClamped() {
        XCTAssertEqual(text(.cycles(99)), "CSr9")
        XCTAssertEqual(text(.cycles(-5)), "CSr0")
        XCTAssertEqual(text(.scrollStep(0)), "CSs1")
        XCTAssertEqual(text(.led(flashes: 20, length: 0)), "CSl91")
        XCTAssertEqual(text(.testTone(slot: 7)), "CT4")
    }

    func testPlaybackOrderToggle() {
        XCTAssertEqual(text(.playbackOrder(soundFirst: true)), "CSo1")
        XCTAssertEqual(text(.playbackOrder(soundFirst: false)), "CSo0")
    }

    func testTonePatternEncoding() {
        // 'g' is index 6, so a 300 ms gap; uppercase means a short beep.
        XCTAssertEqual(TonePattern(steps: [ToneStep(isShort: false, gapMilliseconds: 300)]).encoded(), "g")
        XCTAssertEqual(TonePattern(steps: [ToneStep(isShort: true, gapMilliseconds: 0)]).encoded(), "A")
        XCTAssertEqual(TonePattern(steps: [ToneStep(isShort: false, gapMilliseconds: 1250)]).encoded(), "z")
        // Over-long gaps saturate rather than wrapping into another letter.
        XCTAssertEqual(TonePattern(steps: [ToneStep(isShort: false, gapMilliseconds: 9000)]).encoded(), "z")
    }

    func testTonePatternRoundTrip() {
        for encoded in ["ggA", "GGGG", "gcgcA", "g", "zAzA"] {
            XCTAssertEqual(TonePattern.parse(encoded).encoded(), encoded)
        }
    }

    func testSettingsProduceEveryWrite() {
        let messages = AlertSettings().messages()
        let texts = messages.map { String(data: $0.encoded(), encoding: .ascii)! }
        XCTAssertEqual(messages.count, 10, "5 tone slots plus 5 scalar settings")
        XCTAssertEqual(texts.filter { $0.hasPrefix("CSt") }.count, 5)
        for prefix in ["CSr", "CSl", "CSa", "CSs", "CSo"] {
            XCTAssertTrue(texts.contains { $0.hasPrefix(prefix) }, "missing \(prefix)")
        }
    }
}
