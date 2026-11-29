import SwiftUI
import OlleeProtocol

struct FacesView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager
    @State private var target: Slot = .b

    var body: some View {
        Screen(title: "Faces") {
            Panel(title: "Install to") {
                Picker("Slot", selection: $target) {
                    ForEach([Slot.a, .b, .c, .d], id: \.self) { slot in
                        Text(theme.label(String(describing: slot).uppercased())).tag(slot)
                    }
                }
                .pickerStyle(.segmented)
                if target == .c || target == .d {
                    Text("Slots beyond A and B are not written by the reference app. C may hold its companion face, and D may not be usable.")
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.inkDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ForEach(manager.installableFaces, id: \.id) { face in
                Panel(title: face.name) {
                    Text(face.summary)
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Row(key: "By", value: face.author)
                    Row(key: "Licence", value: face.license ?? "none stated", dim: true)
                    ForEach(face.notes, id: \.self) { note in
                        Text(theme.kind == .terminal ? "# \(note)" : "· \(note)")
                            .font(theme.bodyFont)
                            .foregroundStyle(theme.inkDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ActionButton(title: "Install to \(target.label)") {
                        Task { await manager.install(face, to: target) }
                    }
                    .disabled(!manager.isReady || manager.busy != nil)
                }
            }

            Panel(title: "Not installable here") {
                Text("Magic Eight Ball and Metronome Supreme state no licence, so Cobwebs does not ship them. Fetching them from their own repositories is not built yet.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
