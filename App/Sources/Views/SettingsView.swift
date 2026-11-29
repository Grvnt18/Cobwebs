import SwiftUI
import OlleeProtocol

struct SettingsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager

    var body: some View {
        Screen(title: "Settings") {
            Panel(title: "Look") {
                ForEach(Theme.Kind.allCases) { kind in
                    Button {
                        manager.themeKind = kind
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(manager.themeKind == kind ? "●" : "○")
                                .foregroundStyle(theme.ink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(theme.label(kind.title))
                                    .foregroundStyle(theme.ink)
                                Text(kind.blurb)
                                    .foregroundStyle(theme.inkDim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }
                        .font(theme.bodyFont)
                        .padding(.vertical, 6)
                    }
                }
                Text("All three are monochrome and follow light or dark mode.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
            }

            Panel(title: "App names") {
                Toggle(isOn: $manager.preferences.abbreviationsEnabled) {
                    Text(theme.label("Shorten app names"))
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.ink)
                }
                .tint(theme.emphasis)
                Text("Gmail becomes GML, Messenger becomes TXT, Snapchat becomes SNAP — leaving more of the 16 characters for the sender.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Panel(title: "Device settings") {
                Text("The watch's own settings — power, sensors, backlight, sound — are modelled but not yet writable. Only one of the 29 has a known command, so this screen is waiting on protocol work.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                Row(key: "Known", value: "\(DeviceSettings.implemented.count) of \(DeviceSettings.all.count)")
            }

            Panel(title: "Build") {
                let problems = manager.bundleProblems()
                Row(key: "Faces bundled", value: "\(manager.installableFaces.count)")
                Row(key: "Bundle check",
                    value: problems.isEmpty ? "ok" : "\(problems.count) problem(s)",
                    dim: problems.isEmpty)
                ForEach(problems, id: \.self) { problem in
                    Text(problem)
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
