import SwiftUI

@main
struct CobwebsApp: App {
    @StateObject private var manager = WatchManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(manager)
                .environment(\.theme, Theme.of(manager.themeKind, dark: colorScheme == .dark))
                .preferredColorScheme(nil)
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active: manager.becameActive()
            case .background, .inactive: manager.becameInactive()
            @unknown default: break
            }
        }
    }
}
