import XCTest
@testable import OlleeProtocol

final class FaceLibraryTests: XCTestCase {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The app bundles faces flat, so catalogue paths must still resolve.
    func testFlatResolverMatchesOnFileName() throws {
        let resolver = FlatFaceResolver(files: ["LittleBattery.js": "var x = 1;"])
        XCTAssertEqual(try resolver.source(at: "Faces/thirdparty/LittleBattery.js"), "var x = 1;")
        XCTAssertNil(try resolver.source(at: "Faces/Nope.js"))
    }

    func testEveryBundledFaceResolvesAndFits() throws {
        let library = FaceLibrary(resolver: DirectoryFaceResolver(root: repoRoot))
        XCTAssertEqual(library.validateBundle(), [], "a bundled face is missing or too big")
        XCTAssertEqual(library.installableOffline.count, 6)
    }

    func testSettingsAreAppliedToTheScript() throws {
        let library = FaceLibrary(resolver: DirectoryFaceResolver(root: repoRoot))
        let script = try library.script(for: Catalogue.metronome,
                                        values: ["startBpm": .integer(96)])
        XCTAssertTrue(script.contains("var bpm = 96;"))
        XCTAssertFalse(script.contains("var bpm = 120;"))
    }

    /// Notifications.js is over 8158 bytes with its comments, so the library
    /// must strip them rather than refusing to install it.
    func testAnOversizedSourceIsStrippedToFit() throws {
        let library = FaceLibrary(resolver: DirectoryFaceResolver(root: repoRoot))
        let raw = try library.source(for: Catalogue.notifications)
        XCTAssertGreaterThan(raw.utf8.count, FaceLimits.maxScriptBytes,
                             "this test is pointless if the source already fits")

        let script = try library.script(for: Catalogue.notifications)
        XCTAssertLessThanOrEqual(script.utf8.count, FaceLimits.maxScriptBytes)
        XCTAssertTrue(script.contains("function ble_rx"), "it is still the same face")
    }

    func testStrippingLeavesStringLiteralsAlone() {
        let stripped = FaceLibrary.stripComments("var u = \"http://x\"; // gone\nvar y = 1;\n")
        XCTAssertTrue(stripped.contains("\"http://x\""))
        XCTAssertFalse(stripped.contains("gone"))
    }

    func testAnUnbundledFaceIsReportedNotGuessedAt() {
        let library = FaceLibrary(resolver: FlatFaceResolver(files: [:]))
        XCTAssertThrowsError(try library.source(for: Catalogue.magicEightBall)) { error in
            XCTAssertEqual(error as? FaceLibraryError,
                           .notBundled(id: "cross3y3d.magic-eight-ball"))
        }
    }

    func testAMissingBundledFileIsReported() {
        let library = FaceLibrary(resolver: FlatFaceResolver(files: [:]))
        XCTAssertThrowsError(try library.source(for: Catalogue.coinFlip)) { error in
            guard case .missingSource? = error as? FaceLibraryError else {
                return XCTFail("expected missingSource, got \(error)")
            }
        }
    }
}

final class PersistenceTests: XCTestCase {

    private func temporaryStore<T: Codable>(_ type: T.Type) -> FileStore<T> {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        return FileStore<T>(url: url)
    }

    func testRoundTrip() {
        let store = temporaryStore(StoredPreferences.self)
        defer { store.delete() }

        var preferences = StoredPreferences()
        preferences.abbreviationsEnabled = false
        preferences.abbreviationOverrides = ["gmail": "MAIL"]
        preferences.alerts.cycles = 5
        XCTAssertTrue(store.save(preferences))
        XCTAssertEqual(store.load(), preferences)
    }

    func testMissingFileLoadsAsNil() {
        let store = temporaryStore(StoredPreferences.self)
        XCTAssertNil(store.load())
    }

    func testCorruptFileLoadsAsNilRatherThanCrashing() {
        let store = temporaryStore(StoredPreferences.self)
        defer { store.delete() }
        store.saveRaw(Data("not json".utf8))
        XCTAssertNil(store.load(), "a half-written file must not take the app down")
    }

    /// Settings have to survive JSON and come back identical, or a restart
    /// would quietly change how the watch alerts.
    func testAlertSettingsSurviveARoundTrip() {
        let original = AlertSettings(
            tones: [.rapid, .twoTone, .brief, .singleBeep, .doubleBeep],
            cycles: 4, ledFlashes: 1, ledFlashLength: 5,
            autoReturnCycles: 2, scrollStep: 3, soundBeforeDisplay: true
        )
        let restored = StoredAlertSettings(original).settings
        XCTAssertEqual(restored, original)
    }

    func testFaceValuesSurviveARoundTrip() {
        let values: [FaceValue] = [.integer(7), .decimal(2.5), .boolean(true), .text("abc")]
        for value in values {
            XCTAssertEqual(StoredFaceValue(value).value, value)
        }
    }

    func testStoredPreferencesBuildAnAbbreviationTable() {
        var preferences = StoredPreferences()
        preferences.abbreviationOverrides = ["gmail": "MAIL"]
        XCTAssertEqual(preferences.abbreviations.code(for: "Gmail"), "MAIL")
        preferences.abbreviationsEnabled = false
        XCTAssertEqual(preferences.abbreviations.code(for: "Gmail"), "Gmail")
    }
}
