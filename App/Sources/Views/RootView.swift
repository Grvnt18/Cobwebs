import SwiftUI

struct RootView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager
    @State private var tab = 0

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            TabView(selection: $tab) {
                StatusView().tag(0).tabItem { Label("Watch", systemImage: "applewatch") }
                FacesView().tag(1).tabItem { Label("Faces", systemImage: "square.grid.2x2") }
                NotificationsView().tag(2).tabItem { Label("Alerts", systemImage: "bell") }
                SettingsView().tag(3).tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
            }
            .tint(theme.emphasis)
        }
    }
}

/// One line across the top of every screen, so the connection is never a
/// mystery — the link drops often and the UI should say so plainly.
struct StatusStrip: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(manager.isReady ? theme.emphasis : theme.inkDim)
                .frame(width: 8, height: 8)
            Text(theme.label(manager.busy ?? manager.status.plainDescription))
                .font(theme.bodyFont)
                .foregroundStyle(theme.ink)
            Spacer()
            if manager.pendingCount > 0 {
                Text("\(manager.pendingCount) queued")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
            }
            if manager.status.isWorking || manager.busy != nil {
                ProgressView().scaleEffect(0.7).tint(theme.inkDim)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.line).frame(height: theme.border)
        }
    }
}

/// Wraps a screen in the common chrome so every tab looks the same.
struct Screen<Content: View>: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            StatusStrip()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(theme.label(title))
                        .font(theme.titleFont)
                        .foregroundStyle(theme.ink)
                        .tracking(theme.uppercaseLabels ? 2 : 0)
                    content
                    if let message = manager.lastMessage {
                        Text(message)
                            .font(theme.bodyFont)
                            .foregroundStyle(theme.inkDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
        }
        .background(theme.background)
    }
}
