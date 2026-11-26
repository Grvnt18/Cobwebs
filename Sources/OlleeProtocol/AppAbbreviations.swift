import Foundation

/// Shortens app names so more of the sender survives the 16-character budget.
///
/// Abbreviating on the phone rather than the watch keeps the lookup table out
/// of the face's 8158 bytes and off the 20-byte BLE writes, and it means the
/// user edits the table where there's a keyboard.
public struct AppAbbreviations: Equatable {
    /// When false, app names are passed through unshortened.
    public var isEnabled: Bool
    /// User overrides, keyed by lowercased app name. These win over `builtIn`.
    public var overrides: [String: String]

    public init(isEnabled: Bool = true, overrides: [String: String] = [:]) {
        self.isEnabled = isEnabled
        self.overrides = overrides
    }

    /// Shipped defaults. Everything here is overridable, and the three the
    /// user named are kept as given.
    public static let builtIn: [String: String] = [
        "gmail": "GML",
        "messenger": "TXT",
        "snapchat": "SNAP",
        "x": "X",
        "twitter": "X",
        "messages": "SMS",
        "whatsapp": "WA",
        "signal": "SIG",
        "telegram": "TG",
        "instagram": "IG",
        "facebook": "FB",
        "discord": "DISC",
        "slack": "SLK",
        "reddit": "RDT",
        "youtube": "YT",
        "tiktok": "TIK",
        "linkedin": "LI",
        "outlook": "MAIL",
        "mail": "MAIL",
        "calendar": "CAL",
        "phone": "CALL",
        "facetime": "FT",
        "teams": "TEAM",
        "zoom": "ZOOM",
        "spotify": "SPOT",
        "github": "GIT",
        "uber": "UBER",
        "amazon": "AMZN",
        "paypal": "PAY",
        "venmo": "VNMO",
        "ring": "RING",
        "tesla": "TSLA",
        "strava": "STRV",
    ]

    /// The code for one app name.
    public func code(for app: String) -> String {
        let trimmed = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isEnabled else { return asciiOnly(trimmed) }
        let key = trimmed.lowercased()
        if let override = overrides[key] { return asciiOnly(override) }
        if let known = AppAbbreviations.builtIn[key] { return known }
        return Self.derive(from: trimmed)
    }

    /// Fallback for an app with no entry: the first four letters, uppercased.
    /// Short enough to leave room for a name, recognisable enough to place.
    static func derive(from app: String) -> String {
        let letters = app.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map { Character($0) }
        return String(letters.prefix(4)).uppercased()
    }

    /// Build the label the watch will show: `"<CODE> <who>"`, ASCII only,
    /// trimmed to fit one BLE write. The code is kept whole and the sender
    /// truncated, since the app is what makes a glance useful.
    public func label(
        app: String,
        who: String,
        limit: Int = ForgeChannel.labelBudget
    ) -> String {
        let appCode = code(for: app)
        let sender = asciiOnly(who).trimmingCharacters(in: .whitespacesAndNewlines)

        if sender.isEmpty { return String(appCode.prefix(limit)) }
        guard appCode.count + 1 < limit else { return String(appCode.prefix(limit)) }

        let room = limit - appCode.count - 1
        return appCode + " " + String(sender.prefix(room))
    }

    /// The segment display can only render ASCII, so drop anything else
    /// rather than sending bytes that come out as nonsense.
    private func asciiOnly(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.isASCII && $0.value >= 32 && $0.value < 127 }
                   .map { Character($0) })
    }
}
