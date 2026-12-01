import Foundation

/// One beep in a pattern: how long it sounds, and the silence after it.
///
/// A Forge face gets two beep lengths and nothing else. The watch's alarm
/// engine plays pitched RTTTL melodies with a selectable instrument, but that
/// is not exposed to faces, so a pattern is built from long and short beeps
/// separated by gaps.
public struct ToneStep: Equatable {
    /// `true` uses `Ollee.beepShort()`, `false` uses `Ollee.beep()`.
    public var isShort: Bool
    /// Silence after this beep. Quantised to 50 ms steps, 0...1250 ms.
    public var gapMilliseconds: Int

    public init(isShort: Bool = false, gapMilliseconds: Int = 300) {
        self.isShort = isShort
        self.gapMilliseconds = gapMilliseconds
    }
}

/// A beep pattern, encoded for the watch as one character per beep.
///
/// Lowercase is a long beep, uppercase a short one, and the letter's position
/// in the alphabet is the gap after it in 50 ms steps — so `a` is no gap and
/// `z` is 1250 ms.
public struct TonePattern: Equatable {
    public var steps: [ToneStep]

    public init(steps: [ToneStep]) {
        self.steps = steps
    }

    /// At most this many beeps fit in one 20-byte write after the `CSt0` header.
    public static let maxSteps = ForgeChannel.maxWriteBytes - 4

    public func encoded() -> String {
        steps.prefix(TonePattern.maxSteps).map { step -> String in
            let index = min(25, max(0, step.gapMilliseconds / 50))
            let letter = Character(UnicodeScalar(UInt8(97 + index)))
            return step.isShort ? String(letter).uppercased() : String(letter)
        }.joined()
    }

    public static func parse(_ encoded: String) -> TonePattern {
        TonePattern(steps: encoded.compactMap { character in
            guard let ascii = character.asciiValue else { return nil }
            let isShort = character.isUppercase
            let lower = isShort ? ascii + 32 : ascii
            guard lower >= 97, lower <= 122 else { return nil }
            return ToneStep(isShort: isShort, gapMilliseconds: Int(lower - 97) * 50)
        })
    }

    // Defaults, matching the face's built-in slots.
    public static let doubleBeep = TonePattern.parse("ggA")
    public static let singleBeep = TonePattern.parse("g")
    public static let rapid      = TonePattern.parse("GGGG")
    public static let twoTone    = TonePattern.parse("gcgcA")
    public static let brief      = TonePattern.parse("gA")
}

/// Everything the user can tune about how the watch alerts.
public struct AlertSettings: Equatable {
    /// Five pattern slots. A notification names the slot it should use, so
    /// different senders or apps can sound different.
    public var tones: [TonePattern]
    /// How many times the pattern repeats for one notification, 0...9.
    public var cycles: Int
    /// LED flashes per cycle, 0...9. Runs alongside the beeps, not after them.
    public var ledFlashes: Int
    /// Length of each flash, 1...9 in 50 ms units.
    public var ledFlashLength: Int
    /// Cycles shown before the face drops back to its idle view.
    /// 0 leaves the label on screen until a button is pressed.
    public var autoReturnCycles: Int
    /// Scroll speed, 1...9 in 50 ms units per character.
    public var scrollStep: Int
    /// When true the beep pattern plays all the way through before the LED
    /// flashes and the label appears. When false they all happen together.
    public var soundBeforeDisplay: Bool

    public init(
        tones: [TonePattern] = [.brief, .doubleBeep, .rapid, .twoTone, .singleBeep],
        cycles: Int = 2,
        ledFlashes: Int = 2,
        ledFlashLength: Int = 2,
        autoReturnCycles: Int = 0,
        scrollStep: Int = 7,
        soundBeforeDisplay: Bool = false
    ) {
        self.tones = tones
        self.cycles = cycles
        self.ledFlashes = ledFlashes
        self.ledFlashLength = ledFlashLength
        self.autoReturnCycles = autoReturnCycles
        self.scrollStep = scrollStep
        self.soundBeforeDisplay = soundBeforeDisplay
    }

    /// The writes that push this whole block to the watch.
    public func messages() -> [ForgeMessage] {
        var out: [ForgeMessage] = []
        for (slot, pattern) in tones.prefix(5).enumerated() {
            out.append(.tonePattern(slot: slot, pattern: pattern.encoded()))
        }
        out.append(.cycles(cycles))
        out.append(.led(flashes: ledFlashes, length: ledFlashLength))
        out.append(.autoReturn(autoReturnCycles))
        out.append(.scrollStep(scrollStep))
        out.append(.playbackOrder(soundFirst: soundBeforeDisplay))
        return out
    }
}
