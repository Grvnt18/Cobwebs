import XCTest
@testable import OlleeProtocol

final class CatalogueTests: XCTestCase {

    /// Repository root, found from this file's own path, so the tests can read
    /// the real face sources rather than a copy that could drift.
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OlleeProtocolTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
    }

    private func source(at path: String) throws -> String {
        try String(contentsOf: repositoryRoot.appendingPathComponent(path), encoding: .utf8)
    }

    func testCatalogueIsWellFormed() {
        let all = Catalogue.all
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids must be unique")
        for face in all {
            XCTAssertFalse(face.name.isEmpty)
            XCTAssertFalse(face.summary.isEmpty)
            XCTAssertEqual(Set(face.parameters.map(\.key)).count, face.parameters.count,
                           "\(face.id) has duplicate parameter keys")
            XCTAssertNotNil(Catalogue.face(id: face.id))
        }
    }

    /// A face with nothing worth configuring is allowed to say so.
    func testAFaceMayHaveNoSettings() {
        XCTAssertTrue(Catalogue.coinFlip.parameters.isEmpty)
        XCTAssertTrue(Catalogue.coinFlip.defaultValues.isEmpty)
        XCTAssertEqual(Catalogue.coinFlip.notes.first, "Nothing to configure.")
    }

    /// Our own faces are the ones we can ship and change.
    func testOwnFacesAreAllBundled() {
        for face in Catalogue.own {
            XCTAssertEqual(face.author, "Cobwebs")
            guard case .bundled = face.source else {
                return XCTFail("\(face.id) should ship with Cobwebs")
            }
            XCTAssertTrue(face.isRedistributable)
        }
    }

    /// Every anchor must resolve, exactly once, against the real source.
    /// This is what catches a vendored face drifting out from under the
    /// settings patcher.
    func testBundledFaceAnchorsAllResolve() throws {
        let customizer = FaceCustomizer()
        for face in Catalogue.all {
            guard case let .bundled(path) = face.source else { continue }
            let text = try source(at: path)
            let problems = customizer.validate(face, against: text)
            XCTAssertEqual(problems, [], "\(face.id) at \(path): \(problems)")
        }
    }

    func testBundledFacesExistAndFitTheWatch() throws {
        for face in Catalogue.all {
            guard case let .bundled(path) = face.source else { continue }
            let text = try source(at: path)
            XCTAssertFalse(text.isEmpty, "\(path) is empty")
            // Comments strip out before upload; the raw file is the upper bound.
            XCTAssertLessThanOrEqual(text.utf8.count, 64 * 1024, "\(path) over the 64 KB source limit")
        }
    }

    func testDefaultsAreANoOp() throws {
        let customizer = FaceCustomizer()
        for face in Catalogue.all {
            guard case let .bundled(path) = face.source else { continue }
            let text = try source(at: path)
            let output = try customizer.apply(face.defaultValues, to: text, for: face)
            XCTAssertEqual(output, text, "\(face.id): defaults should change nothing")
        }
    }

    func testChangingASettingRewritesTheSource() throws {
        let face = Catalogue.notifications
        let text = try source(at: "Faces/Notifications.js")
        XCTAssertTrue(text.contains("var MAX = 3;"))

        let output = try FaceCustomizer().apply(["held": .integer(5)], to: text, for: face)
        XCTAssertTrue(output.contains("var MAX = 5;"))
        XCTAssertFalse(output.contains("var MAX = 3;"))
    }

    func testBooleanAndChoiceSettings() throws {
        let simple = Catalogue.simpleNotifications
        let text = try source(at: "Faces/thirdparty/SimpleNotifications.js")
        let output = try FaceCustomizer().apply(
            ["playTone": .boolean(false), "scrollMs": .integer(500)], to: text, for: simple
        )
        XCTAssertTrue(output.contains("var playTone = false;"))
        XCTAssertTrue(output.contains("var SCROLL_MS = 500;"))
        XCTAssertTrue(output.contains("var useLed = true;"), "untouched settings keep their value")

        let battery = Catalogue.littleBattery
        let batteryText = try source(at: "Faces/thirdparty/LittleBattery.js")
        guard case let .choice(options) = battery.parameters[0].kind else {
            return XCTFail("expected a choice parameter")
        }
        let cautious = try FaceCustomizer().apply(
            ["curve": options[1].value], to: batteryText, for: battery
        )
        XCTAssertTrue(cautious.contains("[2.75, 10]"))
        XCTAssertFalse(cautious.contains("[2.7, 10]"))
    }

    func testValuesAreClampedToTheirRange() throws {
        let face = Catalogue.notifications
        let text = try source(at: "Faces/Notifications.js")

        let tooHigh = try FaceCustomizer().apply(["held": .integer(99)], to: text, for: face)
        XCTAssertTrue(tooHigh.contains("var MAX = 5;"), "clamped to the range's top")

        let tooLow = try FaceCustomizer().apply(["held": .integer(-4)], to: text, for: face)
        XCTAssertTrue(tooLow.contains("var MAX = 1;"))
    }

    func testWrongTypeFallsBackToTheDefault() throws {
        let face = Catalogue.notifications
        let text = try source(at: "Faces/Notifications.js")
        let output = try FaceCustomizer().apply(["held": .boolean(true)], to: text, for: face)
        XCTAssertTrue(output.contains("var MAX = 3;"))
    }

    func testUnknownParameterIsRejected() throws {
        let face = Catalogue.notifications
        let text = try source(at: "Faces/Notifications.js")
        XCTAssertThrowsError(
            try FaceCustomizer().apply(["nope": .integer(1)], to: text, for: face)
        ) { error in
            XCTAssertEqual(error as? FaceCustomizerError, .unknownParameter("nope"))
        }
    }

    /// An upstream face that has changed must fail loudly, not silently
    /// install with the wrong settings.
    func testMissingAnchorThrows() {
        let face = Catalogue.magicEightBall
        XCTAssertThrowsError(
            try FaceCustomizer().apply([:], to: "function enter() {}", for: face)
        ) { error in
            guard case let .anchorMissing(parameter, _)? = error as? FaceCustomizerError else {
                return XCTFail("expected anchorMissing, got \(error)")
            }
            XCTAssertEqual(parameter, "tiltsToShake")
        }
    }

    func testAmbiguousAnchorThrows() {
        let face = Catalogue.notifications
        let doubled = "var MAX = 3;\nvar MAX = 3;"
        XCTAssertThrowsError(
            try FaceCustomizer().apply([:], to: doubled, for: face)
        ) { error in
            guard case let .anchorAmbiguous(_, _, count)? = error as? FaceCustomizerError else {
                return XCTFail("expected anchorAmbiguous, got \(error)")
            }
            XCTAssertEqual(count, 2)
        }
    }

    /// Unlicensed faces must not be shipped in this repository.
    func testUnlicensedFacesAreNotBundled() {
        for face in Catalogue.all where face.license == nil && face.author != "Cobwebs" {
            if case .bundled = face.source {
                XCTFail("\(face.id) states no licence and must not be bundled")
            }
            XCTAssertFalse(face.isRedistributable)
        }
        XCTAssertTrue(Catalogue.simpleNotifications.isRedistributable)
        XCTAssertEqual(Catalogue.littleBattery.license, "CC0-1.0")
    }

    func testEveryFaceWithoutALicenceCarriesANote() {
        for face in Catalogue.all where face.license == nil && face.author != "Cobwebs" {
            XCTAssertTrue(
                face.notes.contains { $0.lowercased().contains("licence") },
                "\(face.id) should say why it isn't shipped"
            )
        }
    }
}

final class TaskerMessageTests: XCTestCase {

    private func text(_ message: TaskerMessage) -> String {
        String(data: message.encoded(), encoding: .ascii)!
    }

    func testDocumentedExamples() {
        XCTAssertEqual(text(.notify(text: "Hello", tone: 0, repeats: 0)), "OW00Hello")
        XCTAssertEqual(text(.storePattern(slot: 2, pattern: "ggA")), "OWT|2ggA")
        XCTAssertEqual(text(.previewPattern("ggA")), "OWA|ggA")
    }

    func testClamping() {
        XCTAssertEqual(text(.notify(text: "x", tone: 9, repeats: 44)), "OW49x")
        XCTAssertEqual(text(.storePattern(slot: -1, pattern: "g")), "OWT|0g")
    }

    func testEverythingFitsOneWrite() {
        let messages: [TaskerMessage] = [
            .notify(text: String(repeating: "W", count: 40), tone: 0, repeats: 1),
            .storePattern(slot: 0, pattern: String(repeating: "g", count: 40)),
            .previewPattern(String(repeating: "G", count: 40)),
        ]
        for message in messages {
            XCTAssertLessThanOrEqual(message.encoded().count, ForgeChannel.maxWriteBytes)
        }
    }
}

final class DeviceSettingsTests: XCTestCase {

    func testEverySettingIsWellFormed() {
        XCTAssertEqual(DeviceSettings.all.count, 29)
        XCTAssertEqual(Set(DeviceSettings.all.map(\.key)).count, 29, "keys must be unique")
        for setting in DeviceSettings.all {
            XCTAssertFalse(setting.title.isEmpty)
            XCTAssertFalse(setting.help.isEmpty)
            XCTAssertNotNil(DeviceSettings.setting(key: setting.key))
        }
    }

    func testEverySectionHasSettings() {
        for section in DeviceSetting.Section.allCases {
            XCTAssertFalse(DeviceSettings.inSection(section).isEmpty, "\(section) is empty")
        }
    }

    /// Only the name tag has a command. If this starts failing, a capture
    /// session has borne fruit and the count needs updating.
    func testOnlyTheNameTagIsImplemented() {
        XCTAssertEqual(DeviceSettings.implemented.map(\.key), ["nameTag"])
        XCTAssertEqual(DeviceSettings.setting(key: "nameTag")?.command, 0x2F)
        XCTAssertEqual(DeviceSettings.pending.count, 28)
    }

    /// No setting may claim a command the Forge install path already uses.
    func testNoSettingCollidesWithTheInstallCommands() {
        let reserved: Set<UInt8> = [
            Target.probe, Target.readName, Target.setName,
            Target.readVersion, Target.setVersion, Target.chunk,
        ]
        for setting in DeviceSettings.implemented {
            XCTAssertFalse(reserved.contains(setting.command!),
                           "\(setting.key) collides with an install command")
        }
    }

    func testChoicesMarkedIncompleteCarryOnlyWhatWasSeen() {
        guard case let .choice(options, _, complete)? =
                DeviceSettings.setting(key: "backlightBrightness")?.kind else {
            return XCTFail("expected a choice")
        }
        XCTAssertFalse(complete, "only the current value has been observed")
        XCTAssertEqual(options, ["Max"])

        guard case let .choice(_, _, timeComplete)? =
                DeviceSettings.setting(key: "timeFormat")?.kind else {
            return XCTFail("expected a choice")
        }
        XCTAssertTrue(timeComplete, "the stock app states all three")
    }
}

final class SonnerieTests: XCTestCase {

    private func text(_ message: SonnerieMessage) -> String {
        String(data: message.encoded(), encoding: .ascii)!
    }

    func testEncoding() {
        XCTAssertEqual(text(.mode(.grande)), "CHm5")
        XCTAssertEqual(text(.hourCounting(twelveHour: true)), "CHh1")
        XCTAssertEqual(text(.quietHours(from: 22, to: 8)), "CHn2208")
        XCTAssertEqual(text(.quietHours(from: 0, to: 6)), "CHn0006")
        XCTAssertEqual(text(.gaps(strike: 7, group: 7)), "CHg77")
        XCTAssertEqual(text(.strikeNow), "CHt")
        XCTAssertEqual(text(.silence), "CHx")
    }

    func testEverySettingsWriteFitsOneWrite() {
        for message in SonnerieSettings().messages() {
            XCTAssertLessThanOrEqual(message.encoded().count, ForgeChannel.maxWriteBytes)
        }
    }

    /// Petite strikes hours at the hour and quarters at the quarters.
    func testPetiteSonnerie() {
        let settings = SonnerieSettings(mode: .petite, quietHoursEnabled: false)
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 3, minute: 0, settings: settings),
                       Array(repeating: .hour, count: 3))
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 3, minute: 45, settings: settings),
                       Array(repeating: .quarter, count: 3))
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 3, minute: 20, settings: settings), [])
    }

    /// Grande repeats the hour at every quarter — the distinction that makes
    /// it grande.
    func testGrandeSonnerie() {
        let settings = SonnerieSettings(mode: .grande, quietHoursEnabled: false)
        let quarterTo = SonnerieStrike.scheduled(hour: 3, minute: 45, settings: settings)
        XCTAssertEqual(quarterTo.filter { $0 == .hour }.count, 3)
        XCTAssertEqual(quarterTo.filter { $0 == .quarter }.count, 3)

        let onTheHour = SonnerieStrike.scheduled(hour: 3, minute: 0, settings: settings)
        XCTAssertEqual(onTheHour, Array(repeating: .hour, count: 3))
    }

    func testHourCountingFollowsTheTwelveHourSetting() {
        var settings = SonnerieSettings(mode: .hourly, quietHoursEnabled: false)
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 15, minute: 0, settings: settings).count, 3)
        settings.twelveHour = false
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 15, minute: 0, settings: settings).count, 15)
        settings.twelveHour = true
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 0, minute: 0, settings: settings).count, 12,
                       "midnight strikes twelve, not zero")
    }

    func testQuietHoursWrapPastMidnight() {
        let settings = SonnerieSettings(quietFrom: 22, quietTo: 8)
        XCTAssertTrue(settings.isQuiet(hour: 23))
        XCTAssertTrue(settings.isQuiet(hour: 3))
        XCTAssertTrue(settings.isQuiet(hour: 22))
        XCTAssertFalse(settings.isQuiet(hour: 8))
        XCTAssertFalse(settings.isQuiet(hour: 14))
    }

    func testQuietHoursSilenceTheSchedule() {
        let settings = SonnerieSettings(mode: .grande, quietFrom: 22, quietTo: 8)
        XCTAssertEqual(SonnerieStrike.scheduled(hour: 23, minute: 0, settings: settings), [])
        XCTAssertFalse(SonnerieStrike.scheduled(hour: 9, minute: 0, settings: settings).isEmpty)
    }

    /// The repeater push answers whenever you ask, which is the point of it.
    func testRepeaterIgnoresQuietHours() {
        let gongs = SonnerieStrike.onDemand(hour: 23, minute: 52)
        XCTAssertFalse(gongs.isEmpty)
        XCTAssertEqual(gongs.filter { $0 == .hour }.count, 11)
        XCTAssertEqual(gongs.filter { $0 == .quarter }.count, 3)
        XCTAssertEqual(gongs.filter { $0 == .minute }.count, 7)
    }

    func testRepeaterOnTheHourStrikesHoursOnly() {
        XCTAssertEqual(SonnerieStrike.onDemand(hour: 12, minute: 0),
                       Array(repeating: .hour, count: 12))
    }

    func testDescription() {
        XCTAssertEqual(SonnerieStrike.describe([]), "Silent")
        XCTAssertEqual(
            SonnerieStrike.describe(SonnerieStrike.onDemand(hour: 10, minute: 52)),
            "10 hours, 3 quarters, 7 minutes"
        )
        XCTAssertEqual(SonnerieStrike.describe(SonnerieStrike.onDemand(hour: 1, minute: 0)),
                       "1 hour")
    }

    /// Only the quarter-striking modes need a wake-up every minute.
    func testOnlyQuarterModesNeedMinuteEvents() {
        XCTAssertFalse(SonnerieMode.hourly.needsMinuteEvents)
        XCTAssertFalse(SonnerieMode.single.needsMinuteEvents)
        XCTAssertFalse(SonnerieMode.off.needsMinuteEvents)
        XCTAssertTrue(SonnerieMode.petite.needsMinuteEvents)
        XCTAssertTrue(SonnerieMode.grande.needsMinuteEvents)
        XCTAssertTrue(SonnerieMode.quarters.needsMinuteEvents)
    }
}
