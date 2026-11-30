import Foundation

/// How the watch strikes the time.
///
/// The names are the striking-clock ones, and they mean what they mean in a
/// watch: a *petite sonnerie* strikes the hours at the hour and the quarters
/// at the quarters; a *grande sonnerie* repeats the hour at every quarter.
public enum SonnerieMode: Int, CaseIterable, Codable, Equatable {
    case off = 0
    /// One strike on the hour, whatever the hour.
    case single = 1
    /// The hour count on the hour.
    case hourly = 2
    /// The quarter count at each quarter, no hours.
    case quarters = 3
    /// Hours at the hour, quarters at the quarters.
    case petite = 4
    /// Hours and quarters at every quarter.
    case grande = 5

    public var title: String {
        switch self {
        case .off: return "Off"
        case .single: return "Single strike"
        case .hourly: return "Hour count"
        case .quarters: return "Quarters only"
        case .petite: return "Petite sonnerie"
        case .grande: return "Grande sonnerie"
        }
    }

    public var detail: String {
        switch self {
        case .off: return "Silent until you ask."
        case .single: return "One strike on the hour."
        case .hourly: return "Strikes the hour: three at three o'clock."
        case .quarters: return "A quarter pair for each quarter past, no hours."
        case .petite: return "Hours at the hour, quarters at the quarters."
        case .grande: return "Repeats the hour at every quarter, then the quarters."
        }
    }

    /// Modes that need a wake-up every minute rather than every hour.
    /// An hourly chime costs twelve times fewer wake-ups.
    public var needsMinuteEvents: Bool {
        self == .quarters || self == .petite || self == .grande
    }
}

/// Everything tunable about the striking.
public struct SonnerieSettings: Equatable, Codable {
    public var mode: SonnerieMode
    /// Count 1–12 rather than 0–23. Three strikes at 15:00 rather than fifteen.
    public var twelveHour: Bool
    public var quietHoursEnabled: Bool
    /// Quiet from this hour until `quietTo`. Wraps past midnight.
    public var quietFrom: Int
    public var quietTo: Int
    /// Gap between strikes, 1...9 in 50 ms units.
    public var strikeGap: Int
    /// Gap between groups — hours to quarters to minutes — 1...9 in 100 ms units.
    public var groupGap: Int
    public var flashLED: Bool

    public init(
        mode: SonnerieMode = .petite,
        twelveHour: Bool = true,
        quietHoursEnabled: Bool = true,
        quietFrom: Int = 22,
        quietTo: Int = 8,
        strikeGap: Int = 7,
        groupGap: Int = 7,
        flashLED: Bool = false
    ) {
        self.mode = mode
        self.twelveHour = twelveHour
        self.quietHoursEnabled = quietHoursEnabled
        self.quietFrom = quietFrom
        self.quietTo = quietTo
        self.strikeGap = strikeGap
        self.groupGap = groupGap
        self.flashLED = flashLED
    }

    public func messages() -> [SonnerieMessage] {
        [
            .mode(mode),
            .hourCounting(twelveHour: twelveHour),
            .quietHours(from: quietFrom, to: quietTo),
            .quietHoursEnabled(quietHoursEnabled),
            .gaps(strike: strikeGap, group: groupGap),
            .flashLED(flashLED),
        ]
    }

    /// Whether the chime would sound at this hour.
    public func isQuiet(hour: Int) -> Bool {
        guard quietHoursEnabled, quietFrom != quietTo else { return false }
        if quietFrom < quietTo { return hour >= quietFrom && hour < quietTo }
        return hour >= quietFrom || hour < quietTo
    }
}

/// Messages for `Sonnerie.js`, on the same Forge channel as everything else.
public enum SonnerieMessage: Equatable {
    case mode(SonnerieMode)
    case hourCounting(twelveHour: Bool)
    case quietHours(from: Int, to: Int)
    case quietHoursEnabled(Bool)
    case gaps(strike: Int, group: Int)
    case flashLED(Bool)
    /// Strike the time now, quiet hours or not.
    case strikeNow
    case silence

    public func encoded() -> Data {
        switch self {
        case let .mode(mode):
            return Data("CHm\(mode.rawValue)".utf8)
        case let .hourCounting(twelve):
            return Data("CHh\(twelve ? 1 : 0)".utf8)
        case let .quietHours(from, to):
            return Data(String(format: "CHn%02d%02d",
                               min(23, max(0, from)), min(23, max(0, to))).utf8)
        case let .quietHoursEnabled(on):
            return Data("CHq\(on ? 1 : 0)".utf8)
        case let .gaps(strike, group):
            return Data("CHg\(clamp(strike))\(clamp(group))".utf8)
        case let .flashLED(on):
            return Data("CHl\(on ? 1 : 0)".utf8)
        case .strikeNow:
            return Data("CHt".utf8)
        case .silence:
            return Data("CHx".utf8)
        }
    }

    private func clamp(_ value: Int) -> Int { min(9, max(1, value)) }
}

extension ForgeChannel {
    public func send(_ message: SonnerieMessage) async throws {
        let data = message.encoded()
        guard data.count <= ForgeChannel.maxWriteBytes else {
            throw OlleeError.forgeWriteTooLarge(bytes: data.count)
        }
        try await write(raw: data)
    }
}

/// Works out what a given time sounds like, so the app can preview a pattern
/// without the watch present.
public enum SonnerieStrike {
    public enum Gong: Equatable {
        /// The long beep: the low gong, used for hours.
        case hour
        /// The ding-dong pair of a quarter.
        case quarter
        /// The short beep: the high gong, used for minutes.
        case minute
    }

    /// What the chime sounds at this time, in this mode. Empty means silence.
    public static func scheduled(
        hour: Int, minute: Int, settings: SonnerieSettings
    ) -> [Gong] {
        guard settings.mode != .off, !settings.isQuiet(hour: hour) else { return [] }
        let quarters = minute / 15
        let hours = settings.twelveHour ? (hour % 12 == 0 ? 12 : hour % 12) : hour

        switch settings.mode {
        case .off:
            return []
        case .single:
            return minute == 0 ? [.hour] : []
        case .hourly:
            return minute == 0 ? Array(repeating: .hour, count: hours) : []
        case .quarters:
            guard minute % 15 == 0 else { return [] }
            return Array(repeating: .quarter, count: quarters)
        case .petite:
            guard minute % 15 == 0 else { return [] }
            if minute == 0 { return Array(repeating: .hour, count: hours) }
            return Array(repeating: .quarter, count: quarters)
        case .grande:
            guard minute % 15 == 0 else { return [] }
            return Array(repeating: .hour, count: hours)
                + Array(repeating: .quarter, count: quarters)
                + Array(repeating: .minute, count: minute % 15)
        }
    }

    /// What the repeater push sounds: hours, quarters, then the minutes past
    /// the quarter. Always answers, quiet hours included.
    public static func onDemand(
        hour: Int, minute: Int, twelveHour: Bool = true
    ) -> [Gong] {
        let hours = twelveHour ? (hour % 12 == 0 ? 12 : hour % 12) : hour
        return Array(repeating: .hour, count: hours)
            + Array(repeating: .quarter, count: minute / 15)
            + Array(repeating: .minute, count: minute % 15)
    }

    /// How a sequence reads in words, for a settings screen.
    public static func describe(_ gongs: [Gong]) -> String {
        guard !gongs.isEmpty else { return "Silent" }
        let hours = gongs.filter { $0 == .hour }.count
        let quarters = gongs.filter { $0 == .quarter }.count
        let minutes = gongs.filter { $0 == .minute }.count
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if quarters > 0 { parts.append("\(quarters) quarter\(quarters == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }
}
