import SwiftUI

/// Monochrome by design: no hue anywhere, so contrast and weight do all the
/// work. Three presets, switchable in Settings so you can judge them on the
/// device rather than in a screenshot.
struct Theme: Equatable, Identifiable {

    enum Kind: String, CaseIterable, Identifiable, Codable {
        /// Looks like the watch: pale grey-green field, near-black ink,
        /// everything boxy and squared off.
        case lcd
        /// Looks like a printed page: pure black on white, hairline rules,
        /// generous spacing, nothing boxed in.
        case paper
        /// Looks like a terminal: dark field, monospaced throughout,
        /// bracketed labels.
        case terminal

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lcd: return "LCD"
            case .paper: return "Paper"
            case .terminal: return "Terminal"
            }
        }

        var blurb: String {
            switch self {
            case .lcd: return "Like the watch. Boxy, segment-ish, pale field."
            case .paper: return "Like a page. Hairlines, space, high contrast."
            case .terminal: return "Like a console. Monospaced, dark, bracketed."
            }
        }
    }

    var id: String { kind.rawValue }
    let kind: Kind

    // Greys only. Light and dark variants chosen per scheme at use sites.
    let background: Color
    let surface: Color
    let ink: Color
    let inkDim: Color
    let line: Color
    /// For the one thing on screen that matters most. Still monochrome —
    /// it is the darkest or brightest value available, not a colour.
    let emphasis: Color

    let corner: CGFloat
    let border: CGFloat
    let bodyFont: Font
    let titleFont: Font
    let numeralFont: Font
    let uppercaseLabels: Bool

    /// A near-neutral with a slight green bias, so the LCD theme reads as the
    /// device without introducing a hue anyone would call a colour.
    static func grey(_ level: Double, green: Double = 0) -> Color {
        Color(red: level, green: min(1, level + green), blue: level)
    }

    static func of(_ kind: Kind, dark: Bool) -> Theme {
        switch kind {
        case .lcd:
            // Faintly green rather than neutral grey: a segment LCD field has
            // a cast, and the theme reads as the device without using colour.
            return Theme(
                kind: .lcd,
                background: dark ? Theme.grey(0.088, green: 0.004) : Theme.grey(0.845, green: 0.012),
                surface: dark ? Theme.grey(0.150, green: 0.004) : Theme.grey(0.900, green: 0.012),
                ink: dark ? Theme.grey(0.922, green: 0.004) : Theme.grey(0.105, green: 0.004),
                inkDim: dark ? Theme.grey(0.558, green: 0.004) : Theme.grey(0.428, green: 0.008),
                line: dark ? Theme.grey(0.302, green: 0.004) : Theme.grey(0.620, green: 0.010),
                emphasis: dark ? Color(white: 1.0) : Color(white: 0.0),
                corner: 3,
                border: 1.5,
                bodyFont: .system(.body, design: .rounded).weight(.medium),
                titleFont: .system(.title3, design: .rounded).weight(.heavy),
                numeralFont: .system(.largeTitle, design: .rounded).weight(.black),
                uppercaseLabels: true
            )
        case .paper:
            return Theme(
                kind: .paper,
                background: dark ? Color(white: 0.04) : Color(white: 1.0),
                surface: dark ? Color(white: 0.04) : Color(white: 1.0),
                ink: dark ? Color(white: 0.96) : Color(white: 0.06),
                inkDim: dark ? Color(white: 0.58) : Color(white: 0.45),
                line: dark ? Color(white: 0.22) : Color(white: 0.85),
                emphasis: dark ? Color(white: 1.0) : Color(white: 0.0),
                corner: 0,
                border: 0.5,
                bodyFont: .system(.body),
                titleFont: .system(.title2).weight(.semibold),
                numeralFont: .system(.largeTitle).weight(.light),
                uppercaseLabels: false
            )
        case .terminal:
            return Theme(
                kind: .terminal,
                background: dark ? Color(white: 0.02) : Color(white: 0.12),
                surface: dark ? Color(white: 0.07) : Color(white: 0.17),
                ink: dark ? Color(white: 0.88) : Color(white: 0.92),
                inkDim: dark ? Color(white: 0.48) : Color(white: 0.55),
                line: dark ? Color(white: 0.20) : Color(white: 0.28),
                emphasis: Color(white: 1.0),
                corner: 2,
                border: 1,
                bodyFont: .system(.body, design: .monospaced),
                titleFont: .system(.headline, design: .monospaced),
                numeralFont: .system(.largeTitle, design: .monospaced).weight(.bold),
                uppercaseLabels: true
            )
        }
    }

    func label(_ text: String) -> String {
        uppercaseLabels ? text.uppercased() : text
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.of(.lcd, dark: false)
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

// MARK: - Shared chrome

/// A bordered block. Square in LCD, rule-free in Paper, bracketed in Terminal.
struct Panel<Content: View>: View {
    @Environment(\.theme) private var theme
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(theme.kind == .terminal ? "[ \(theme.label(title)) ]" : theme.label(title))
                    .font(theme.kind == .paper ? theme.bodyFont.weight(.semibold) : theme.titleFont)
                    .foregroundStyle(theme.inkDim)
                    .tracking(theme.uppercaseLabels ? 1.2 : 0)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(theme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: theme.corner)
                .stroke(theme.line, lineWidth: theme.border)
        )
        .clipShape(RoundedRectangle(cornerRadius: theme.corner))
    }
}

/// A full-width action. Filled in LCD and Terminal, underlined in Paper.
struct ActionButton: View {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(theme.label(title))
                .font(theme.bodyFont.weight(.semibold))
                .tracking(theme.uppercaseLabels ? 1.1 : 0)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .foregroundStyle(theme.kind == .paper ? theme.ink : theme.background)
        .background(theme.kind == .paper ? Color.clear : theme.emphasis)
        .overlay(alignment: .bottom) {
            if theme.kind == .paper {
                Rectangle().fill(theme.ink).frame(height: 1)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: theme.corner)
                .stroke(theme.kind == .paper ? .clear : theme.line, lineWidth: theme.border)
        )
        .clipShape(RoundedRectangle(cornerRadius: theme.corner))
        .opacity(isEnabled ? 1 : 0.35)
    }
}

/// A key/value row, which is most of this app.
struct Row: View {
    @Environment(\.theme) private var theme
    let key: String
    let value: String
    var dim = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(theme.label(key))
                .foregroundStyle(theme.inkDim)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(dim ? theme.inkDim : theme.ink)
                .multilineTextAlignment(.trailing)
        }
        .font(theme.bodyFont)
    }
}
