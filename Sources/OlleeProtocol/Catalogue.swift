import Foundation

/// The faces Cobwebs knows how to install and configure.
///
/// Faces under a licence that permits redistribution are shipped in `Faces/`.
/// The rest are fetched from their own repositories at install time, because
/// their projects state no licence — which means all rights reserved, whatever
/// their visibility on GitHub.
public enum Catalogue {

    public static var all: [FaceDefinition] {
        [notifications, sonnerie, metronome, coinFlip,
         simpleNotifications, littleBattery,
         magicEightBall, metronomeSupreme]
    }

    /// Faces Cobwebs wrote, so they can be shipped and changed freely.
    public static var own: [FaceDefinition] {
        [notifications, sonnerie, metronome, coinFlip]
    }

    public static func face(id: String) -> FaceDefinition? {
        all.first { $0.id == id }
    }

    // MARK: - Cobwebs' own

    public static let notifications = FaceDefinition(
        id: "cobwebs.notifications",
        name: "Notifications",
        summary: "App-and-sender labels pushed from the phone, with the 3 most recent reviewable.",
        author: "Cobwebs",
        repository: "https://github.com/Grvnt18/Cobwebs",
        license: nil,
        source: .bundled(path: "Faces/Notifications.js"),
        parameters: [
            FaceParameter(
                key: "held",
                title: "Notifications kept",
                help: "How many recent notifications you can scroll back through.",
                kind: .integer(range: 1...5, unit: nil),
                defaultValue: .integer(3),
                patch: SourcePatch(find: "var MAX = 3;", template: "var MAX = {value};")
            ),
            // Everything below is pushed over BLE while the face runs, so it
            // changes without reinstalling. See AlertSettings.
            FaceParameter(
                key: "cycles",
                title: "Alert repeats",
                help: "How many times the beep pattern repeats per notification.",
                kind: .integer(range: 0...9, unit: nil),
                defaultValue: .integer(2), patch: nil
            ),
            FaceParameter(
                key: "ledFlashes",
                title: "LED flashes",
                help: "Flashes per alert cycle, alongside the beeps.",
                kind: .integer(range: 0...9, unit: nil),
                defaultValue: .integer(2), patch: nil
            ),
            FaceParameter(
                key: "ledFlashLength",
                title: "Flash length",
                help: "How long each flash lasts.",
                kind: .integer(range: 1...9, unit: "×50 ms"),
                defaultValue: .integer(2), patch: nil
            ),
            FaceParameter(
                key: "autoReturnCycles",
                title: "Return to idle after",
                help: "Alert cycles before the label clears. 0 leaves it up until you press a button.",
                kind: .integer(range: 0...9, unit: "cycles"),
                defaultValue: .integer(0), patch: nil
            ),
            FaceParameter(
                key: "scrollStep",
                title: "Scroll speed",
                help: "Time per character as the label scrolls.",
                kind: .integer(range: 1...9, unit: "×50 ms"),
                defaultValue: .integer(7), patch: nil
            ),
            FaceParameter(
                key: "soundBeforeDisplay",
                title: "Finish the sound first",
                help: "Play the whole beep pattern before the LED flashes and the label appears.",
                kind: .boolean,
                defaultValue: .boolean(false), patch: nil
            ),
        ],
        notes: [
            "Background alerts need the watch's Bluetooth left on.",
            "Settings live in the watch's RAM, so they are pushed again on reconnect.",
        ]
    )

    public static let metronome = FaceDefinition(
        id: "cobwebs.metronome",
        name: "Metronome",
        summary: "Tempo, bar accent and subdivision, with tap tempo on tilt.",
        author: "Cobwebs",
        repository: "https://github.com/Grvnt18/Cobwebs",
        license: nil,
        source: .bundled(path: "Faces/Metronome.js"),
        parameters: [
            FaceParameter(
                key: "startBpm",
                title: "Starting tempo",
                help: "The tempo the face opens at.",
                kind: .integer(range: 20...300, unit: "bpm"),
                defaultValue: .integer(120),
                patch: SourcePatch(find: "var bpm = 120;", template: "var bpm = {value};")
            ),
            FaceParameter(
                key: "startBeats",
                title: "Beats per bar",
                help: "Where the accent falls. 1 accents nothing.",
                kind: .integer(range: 1...16, unit: "beats"),
                defaultValue: .integer(4),
                patch: SourcePatch(find: "var beats = 4;", template: "var beats = {value};")
            ),
            FaceParameter(
                key: "startSubdivision",
                title: "Subdivision",
                help: "Clicks per beat.",
                kind: .integer(range: 1...4, unit: nil),
                defaultValue: .integer(1),
                patch: SourcePatch(find: "var sub = 1;", template: "var sub = {value};")
            ),
            FaceParameter(
                key: "minBpm",
                title: "Slowest tempo",
                help: "Lower end of the range the buttons cover.",
                kind: .integer(range: 10...200, unit: "bpm"),
                defaultValue: .integer(20),
                patch: SourcePatch(find: "var MIN_BPM = 20;", template: "var MIN_BPM = {value};")
            ),
            FaceParameter(
                key: "maxBpm",
                title: "Fastest tempo",
                help: "Upper end of the range the buttons cover.",
                kind: .integer(range: 60...400, unit: "bpm"),
                defaultValue: .integer(300),
                patch: SourcePatch(find: "var MAX_BPM = 300;", template: "var MAX_BPM = {value};")
            ),
            FaceParameter(
                key: "maxBeats",
                title: "Most beats per bar",
                help: "How far the beats field counts before wrapping.",
                kind: .integer(range: 2...32, unit: "beats"),
                defaultValue: .integer(16),
                patch: SourcePatch(find: "var MAX_BEATS = 16;", template: "var MAX_BEATS = {value};")
            ),
            FaceParameter(
                key: "maxSubdivision",
                title: "Most subdivisions",
                help: "How far the subdivision field counts before wrapping.",
                kind: .integer(range: 2...8, unit: nil),
                defaultValue: .integer(4),
                patch: SourcePatch(find: "var MAX_SUB = 4;", template: "var MAX_SUB = {value};")
            ),
            FaceParameter(
                key: "repeatMs",
                title: "Hold repeat rate",
                help: "How fast a field steps while you hold L.",
                kind: .integer(range: 60...500, unit: "ms"),
                defaultValue: .integer(140),
                patch: SourcePatch(find: "var REPEAT_MS = 140;", template: "var REPEAT_MS = {value};")
            ),
            FaceParameter(
                key: "repeatFastMs",
                title: "Accelerated repeat rate",
                help: "The faster rate a long hold speeds up to.",
                kind: .integer(range: 20...200, unit: "ms"),
                defaultValue: .integer(60),
                patch: SourcePatch(find: "var REPEAT_FAST_MS = 60;", template: "var REPEAT_FAST_MS = {value};")
            ),
            FaceParameter(
                key: "tapMin",
                title: "Taps to set tempo",
                help: "How many tilts in time before tap tempo takes effect.",
                kind: .integer(range: 2...6, unit: "taps"),
                defaultValue: .integer(3),
                patch: SourcePatch(find: "var TAP_MIN = 3;", template: "var TAP_MIN = {value};")
            ),
        ],
        notes: [
            "Opens silent. Press A to start it.",
            "Tilt is tap tempo, and optional: the buttons set everything.",
            "A running metronome needs a fast timer, which costs battery. It stops on exit and never runs in the background.",
        ]
    )

    public static let sonnerie = FaceDefinition(
        id: "cobwebs.sonnerie",
        name: "Sonnerie",
        summary: "Hour chime and minute repeater, from a single strike to grande sonnerie.",
        author: "Cobwebs",
        repository: "https://github.com/Grvnt18/Cobwebs",
        license: nil,
        source: .bundled(path: "Faces/Sonnerie.js"),
        parameters: [
            FaceParameter(
                key: "mode",
                title: "Striking",
                help: "How the watch marks the time.",
                kind: .choice(options: SonnerieMode.allCases.map {
                    (label: $0.title, value: FaceValue.integer($0.rawValue))
                }),
                defaultValue: .integer(SonnerieMode.petite.rawValue),
                patch: SourcePatch(find: "var mode = 4;", template: "var mode = {value};")
            ),
            FaceParameter(
                key: "twelveHour",
                title: "Count 1 to 12",
                help: "Three strikes at three in the afternoon rather than fifteen.",
                kind: .boolean,
                defaultValue: .boolean(true),
                patch: SourcePatch(find: "var twelveHour = true;", template: "var twelveHour = {value};")
            ),
            FaceParameter(
                key: "quietFrom",
                title: "Quiet from",
                help: "The hour the chime goes silent.",
                kind: .integer(range: 0...23, unit: "o'clock"),
                defaultValue: .integer(22),
                patch: SourcePatch(find: "var quietFrom = 22;", template: "var quietFrom = {value};")
            ),
            FaceParameter(
                key: "quietTo",
                title: "Quiet until",
                help: "The hour it starts again. Wraps past midnight.",
                kind: .integer(range: 0...23, unit: "o'clock"),
                defaultValue: .integer(8),
                patch: SourcePatch(find: "var quietTo = 8;", template: "var quietTo = {value};")
            ),
            FaceParameter(
                key: "strikeGap",
                title: "Strike spacing",
                help: "Time between one strike and the next.",
                kind: .integer(range: 1...9, unit: "×50 ms"),
                defaultValue: .integer(7),
                patch: SourcePatch(find: "var strikeGap = 7;", template: "var strikeGap = {value};")
            ),
            FaceParameter(
                key: "groupGap",
                title: "Group pause",
                help: "The pause between hours, quarters and minutes.",
                kind: .integer(range: 2...20, unit: "×50 ms"),
                defaultValue: .integer(14),
                patch: SourcePatch(find: "var groupGap = 14;", template: "var groupGap = {value};")
            ),
            FaceParameter(
                key: "pairGap",
                title: "Quarter ding-dong",
                help: "The gap inside a quarter's two-gong pair.",
                kind: .integer(range: 1...9, unit: "×50 ms"),
                defaultValue: .integer(4),
                patch: SourcePatch(find: "var pairGap = 4;", template: "var pairGap = {value};")
            ),
            FaceParameter(
                key: "flashLED",
                title: "Flash with each strike",
                help: "Costs battery, but lets you count the strikes in the dark.",
                kind: .boolean,
                defaultValue: .boolean(false),
                patch: SourcePatch(find: "var useLed = false;", template: "var useLed = {value};")
            ),
        ],
        notes: [
            "Press A for the repeater: hours, quarters, then minutes past the quarter — it answers during quiet hours too.",
            "The watch has its own hourly chime, with its own active-hours window, in the Alarms screen. Turn it off or both will sound.",
            "The background subscription follows the mode: an hourly chime wakes the watch once an hour, quarters wake it every minute.",
            "A face gets two beep lengths and no pitch, so hours are the long gong, minutes the short, and a quarter is the pair. The watch's alarm engine does play melodies; faces cannot reach it.",
        ]
    )

    public static let coinFlip = FaceDefinition(
        id: "cobwebs.coin-flip",
        name: "Coin Flip",
        summary: "Press a button for heads or tails.",
        author: "Cobwebs",
        repository: "https://github.com/Grvnt18/Cobwebs",
        license: nil,
        source: .bundled(path: "Faces/CoinFlip.js"),
        parameters: [],
        notes: [
            "Nothing to configure.",
            "Either button flips; triple tap does the same.",
        ]
    )

    // MARK: - CC0, shipped with Cobwebs

    public static let simpleNotifications = FaceDefinition(
        id: "olleetasker.simple-notifications",
        name: "Simple Notifications",
        summary: "Shows the last message received, with five beep patterns and an LED flash.",
        author: "cbnathanael",
        repository: "https://github.com/cbnathanael/OlleeTasker",
        license: "CC0-1.0",
        source: .bundled(path: "Faces/thirdparty/SimpleNotifications.js"),
        parameters: [
            FaceParameter(
                key: "scrollMs",
                title: "Scroll speed",
                help: "Milliseconds per character while the message scrolls.",
                kind: .integer(range: 100...900, unit: "ms"),
                defaultValue: .integer(350),
                patch: SourcePatch(find: "var SCROLL_MS = 350;", template: "var SCROLL_MS = {value};")
            ),
            FaceParameter(
                key: "idleMs",
                title: "Idle after",
                help: "How long the message stays before the face goes idle.",
                kind: .integer(range: 2000...60000, unit: "ms"),
                defaultValue: .integer(10000),
                patch: SourcePatch(find: "var IDLE_MS = 10000;", template: "var IDLE_MS = {value};")
            ),
            FaceParameter(
                key: "noteOnMs",
                title: "Beep light length",
                help: "How long the LED stays lit for each beep.",
                kind: .integer(range: 20...300, unit: "ms"),
                defaultValue: .integer(80),
                patch: SourcePatch(find: "var NOTE_ON_MS = 80;", template: "var NOTE_ON_MS = {value};")
            ),
            FaceParameter(
                key: "playTone",
                title: "Play tones",
                help: "Start with notification tones on. The A button toggles it on the watch.",
                kind: .boolean,
                defaultValue: .boolean(true),
                patch: SourcePatch(find: "var playTone = true;", template: "var playTone = {value};")
            ),
            FaceParameter(
                key: "useLed",
                title: "Flash the LED",
                help: "Start with the LED flash on. The L button toggles it on the watch.",
                kind: .boolean,
                defaultValue: .boolean(true),
                patch: SourcePatch(find: "var useLed = true;", template: "var useLed = {value};")
            ),
        ],
        notes: [
            "Its own BLE protocol is separate from Cobwebs': see TaskerMessage.",
            "Tone patterns are set at runtime, not by reinstalling.",
            "Public domain under CC0 1.0; credited anyway.",
        ]
    )

    public static let littleBattery = FaceDefinition(
        id: "olleetasker.little-battery",
        name: "Little Battery",
        summary: "Battery voltage in the day digits and an estimated percentage in the main digits.",
        author: "cbnathanael",
        repository: "https://github.com/cbnathanael/OlleeTasker",
        license: "CC0-1.0",
        source: .bundled(path: "Faces/thirdparty/LittleBattery.js"),
        parameters: [
            FaceParameter(
                key: "curve",
                title: "Voltage curve",
                help: "How voltage maps to a percentage. Pick the one that matches how your watch actually behaves.",
                kind: .choice(options: [
                    ("Standard (2.6-3.0 V)", .text("[[2.6, 0], [2.7, 10], [2.8, 45], [2.9, 75], [3.0, 100]]")),
                    ("Cautious (flat early)", .text("[[2.6, 0], [2.75, 10], [2.85, 40], [2.95, 70], [3.05, 100]]")),
                    ("Optimistic (flat late)", .text("[[2.55, 0], [2.65, 15], [2.8, 55], [2.9, 85], [3.0, 100]]")),
                ]),
                defaultValue: .text("[[2.6, 0], [2.7, 10], [2.8, 45], [2.9, 75], [3.0, 100]]"),
                patch: SourcePatch(
                    find: "var pts = [[2.6, 0], [2.7, 10], [2.8, 45], [2.9, 75], [3.0, 100]];",
                    template: "var pts = {value};"
                )
            ),
        ],
        notes: [
            "Reads the battery once per entry, so it costs almost nothing to run.",
            "Public domain under CC0 1.0; credited anyway.",
        ]
    )

    // MARK: - No licence stated: fetched, never redistributed

    public static let magicEightBall = FaceDefinition(
        id: "cross3y3d.magic-eight-ball",
        name: "Magic Eight Ball",
        summary: "Tilt for one of twenty answers, scrolling until you tilt again.",
        author: "cross3y3d",
        repository: "https://github.com/cross3y3d/MagicEightBall",
        license: nil,
        source: .upstream(repository: "https://github.com/cross3y3d/MagicEightBall", path: "main.js"),
        parameters: [
            FaceParameter(
                key: "tiltsToShake",
                title: "Tilts to shake",
                help: "How many tilts it takes to draw an answer. The original needs five.",
                kind: .integer(range: 1...9, unit: "tilts"),
                defaultValue: .integer(5),
                patch: SourcePatch(find: "tiltCounter >= 5", template: "tiltCounter >= {value}")
            ),
            FaceParameter(
                key: "scrollMs",
                title: "Scroll speed",
                help: "Milliseconds per character as the answer scrolls.",
                kind: .integer(range: 100...900, unit: "ms"),
                defaultValue: .integer(250),
                patch: SourcePatch(find: "}, 250);", template: "}, {value});")
            ),
        ],
        notes: [
            "States no licence, so Cobwebs fetches it rather than shipping it.",
            "Tilt is the only input: with gestures off on the watch there is no way to use it.",
            "It has no exit(), so its scroll timer id is never reset. Harmless, but it means the scroll does not resume when you come back to the face.",
            "The answer scrolls indefinitely, which keeps a timer running and costs battery.",
        ]
    )

    public static let metronomeSupreme = FaceDefinition(
        id: "elementarsatz.metronome-supreme",
        name: "Metronome Supreme",
        summary: "Metronome with subdivisions and time-signature accents, driven by both buttons.",
        author: "Elementarsatz",
        repository: "https://github.com/Elementarsatz/metronome_supreme",
        license: nil,
        source: .upstream(
            repository: "https://github.com/Elementarsatz/metronome_supreme",
            path: "metronomeSupreme.js"
        ),
        parameters: [
            FaceParameter(
                key: "startBpm",
                title: "Starting tempo",
                help: "The tempo the face opens at.",
                kind: .integer(range: 20...300, unit: "bpm"),
                defaultValue: .integer(80),
                patch: SourcePatch(find: "var bpm = 80,", template: "var bpm = {value},")
            ),
            FaceParameter(
                key: "minBpm",
                title: "Slowest tempo",
                help: "Lower limit for the buttons.",
                kind: .integer(range: 10...200, unit: "bpm"),
                defaultValue: .integer(20),
                patch: SourcePatch(find: "MIN_BPM = 20,", template: "MIN_BPM = {value},")
            ),
            FaceParameter(
                key: "maxBpm",
                title: "Fastest tempo",
                help: "Upper limit for the buttons.",
                kind: .integer(range: 60...400, unit: "bpm"),
                defaultValue: .integer(300),
                patch: SourcePatch(find: "MAX_BPM = 300,", template: "MAX_BPM = {value},")
            ),
            FaceParameter(
                key: "repeatMs",
                title: "Hold repeat rate",
                help: "How fast the tempo steps while you hold a button.",
                kind: .integer(range: 50...500, unit: "ms"),
                defaultValue: .integer(100),
                patch: SourcePatch(find: "REPEAT_MS = 100,", template: "REPEAT_MS = {value},")
            ),
            FaceParameter(
                key: "maxSubdivision",
                title: "Subdivisions",
                help: "How many subdivisions the L button cycles through in option mode.",
                kind: .integer(range: 2...8, unit: nil),
                defaultValue: .integer(4),
                patch: SourcePatch(find: "MAX_SUB = 4,", template: "MAX_SUB = {value},")
            ),
            FaceParameter(
                key: "maxTimeSignature",
                title: "Time signatures",
                help: "How many beats per bar the A button cycles through in option mode.",
                kind: .integer(range: 2...16, unit: nil),
                defaultValue: .integer(8),
                patch: SourcePatch(find: "MAX_TSIG = 8;", template: "MAX_TSIG = {value};")
            ),
            FaceParameter(
                key: "blinkMs",
                title: "Option-mode blink",
                help: "How fast the display blinks to show you are in option mode.",
                kind: .integer(range: 200...1000, unit: "ms"),
                defaultValue: .integer(500),
                patch: SourcePatch(
                    find: "Ollee.setInterval(\"blinkShow()\", 500)",
                    template: "Ollee.setInterval(\"blinkShow()\", {value})"
                )
            ),
        ],
        notes: [
            "States no licence, so Cobwebs fetches it rather than shipping it.",
            "It starts ticking as soon as you open it, which beeps immediately and runs a timer.",
            "Known upstream bug: in doublePress() the option-mode A branch passes pressTimer as setTimeout's delay instead of 70, and the stopTimeout() results are discarded so pressTimer is never reset. The author notes triple-tap does not work.",
            "Based on Gregor's metronome example in the Forge repository.",
        ]
    )
}
