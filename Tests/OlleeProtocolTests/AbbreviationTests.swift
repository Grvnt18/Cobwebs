import XCTest
@testable import OlleeProtocol

final class AbbreviationTests: XCTestCase {

    func testTheNamedDefaults() {
        let abbreviations = AppAbbreviations()
        XCTAssertEqual(abbreviations.code(for: "Gmail"), "GML")
        XCTAssertEqual(abbreviations.code(for: "Messenger"), "TXT")
        XCTAssertEqual(abbreviations.code(for: "Snapchat"), "SNAP")
    }

    func testLookupIgnoresCaseAndSpacing() {
        let abbreviations = AppAbbreviations()
        XCTAssertEqual(abbreviations.code(for: "  gmail "), "GML")
        XCTAssertEqual(abbreviations.code(for: "SNAPCHAT"), "SNAP")
    }

    func testToggleOff() {
        let abbreviations = AppAbbreviations(isEnabled: false)
        XCTAssertEqual(abbreviations.code(for: "Gmail"), "Gmail")
        XCTAssertEqual(abbreviations.label(app: "Gmail", who: "Indeed"), "Gmail Indeed")
    }

    func testOverridesBeatBuiltIns() {
        let abbreviations = AppAbbreviations(isEnabled: true, overrides: ["gmail": "MAIL"])
        XCTAssertEqual(abbreviations.code(for: "Gmail"), "MAIL")
    }

    func testUnknownAppFallsBackToFourLetters() {
        let abbreviations = AppAbbreviations()
        XCTAssertEqual(abbreviations.code(for: "Monzo"), "MONZ")
        XCTAssertEqual(abbreviations.code(for: "Hot Dice"), "HOTD")
    }

    func testTheExamplesFromTheSpec() {
        let abbreviations = AppAbbreviations()
        XCTAssertEqual(abbreviations.label(app: "X", who: "Joe Rogan"), "X Joe Rogan")
        XCTAssertEqual(abbreviations.label(app: "Messenger", who: "Dani"), "TXT Dani")
        XCTAssertEqual(abbreviations.label(app: "Gmail", who: "Indeed"), "GML Indeed")
    }

    func testLabelsNeverExceedTheWriteBudget() {
        let abbreviations = AppAbbreviations()
        let label = abbreviations.label(app: "Instagram", who: "Somebody With A Very Long Name")
        XCTAssertLessThanOrEqual(label.count, ForgeChannel.labelBudget)
        // The app code survives; the sender is what gets cut.
        XCTAssertTrue(label.hasPrefix("IG "))
    }

    func testNonASCIIIsDropped() {
        let abbreviations = AppAbbreviations()
        XCTAssertEqual(abbreviations.label(app: "Gmail", who: "José 🎉"), "GML Jos")
    }

    func testEmptySenderGivesJustTheApp() {
        XCTAssertEqual(AppAbbreviations().label(app: "Snapchat", who: "  "), "SNAP")
    }

    func testEncodedNotificationStillFitsAfterAbbreviation() {
        let abbreviations = AppAbbreviations()
        for (app, who) in [("Gmail", "Indeed"), ("X", "Joe Rogan"), ("Instagram", "A Long Name Here")] {
            let label = abbreviations.label(app: app, who: who)
            let encoded = ForgeMessage.notification(label: label, tone: 0, urgent: false).encoded()
            XCTAssertLessThanOrEqual(encoded.count, ForgeChannel.maxWriteBytes)
        }
    }
}
