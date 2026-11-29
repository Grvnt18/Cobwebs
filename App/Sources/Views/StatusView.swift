import SwiftUI
import OlleeProtocol

struct StatusView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager

    var body: some View {
        Screen(title: "Watch") {
            Panel(title: "Connection") {
                Row(key: "Status", value: manager.status.plainDescription)
                Row(key: "Queued", value: "\(manager.pendingCount)")
                HStack(spacing: 10) {
                    ActionButton(title: manager.isReady ? "Reconnect" : "Connect") {
                        manager.connect()
                    }
                    if manager.isReady {
                        ActionButton(title: "Disconnect") { manager.disconnect() }
                    }
                }
            }

            Panel(title: "Slots") {
                if manager.slots.isEmpty {
                    Text("Nothing read yet.")
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.inkDim)
                } else {
                    ForEach(manager.slots, id: \.slot) { info in
                        Row(key: info.slot.label,
                            value: info.name.isEmpty ? "—" : info.name
                                + (info.version.map { "  v\($0)" } ?? ""))
                    }
                }
                ActionButton(title: "Read slots") {
                    Task { await manager.refreshSlots() }
                }
                .disabled(!manager.isReady)
            }

            Panel(title: "If it will not connect") {
                VStack(alignment: .leading, spacing: 8) {
                    bullet("Turn Bluetooth on at the watch — it is off by default.")
                    bullet("Enable Bluetooth always on in the Ollee app, or the watch stops advertising and nothing can reconnect.")
                    bullet("Quit the Ollee app. The watch talks to one app at a time.")
                    bullet("The watch hangs up after 3 minutes of silence. Cobwebs keeps it awake while open, and reconnects when you come back.")
                }
            }
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(theme.kind == .terminal ? ">" : "—").foregroundStyle(theme.inkDim)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(theme.bodyFont)
        .foregroundStyle(theme.inkDim)
    }
}
