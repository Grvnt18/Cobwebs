import SwiftUI
import OlleeProtocol

struct NotificationsView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var manager: WatchManager
    @State private var testApp = "Gmail"
    @State private var testWho = "Indeed"

    private var preview: String {
        manager.preferences.abbreviations.label(app: testApp, who: testWho)
    }

    var body: some View {
        Screen(title: "Alerts") {
            Panel(title: "Send a test") {
                LabeledField(label: "App", text: $testApp)
                LabeledField(label: "From", text: $testWho)
                Row(key: "Watch shows", value: preview.isEmpty ? "—" : preview)
                Row(key: "Bytes", value: "\(preview.utf8.count) of \(ForgeChannel.labelBudget)")
                ActionButton(title: "Send") {
                    Task { await manager.sendTestNotification(app: testApp, who: testWho) }
                }
            }

            Panel(title: "Alerting") {
                Stepper(value: $manager.preferences.alerts.cycles, in: 0...9) {
                    Row(key: "Repeats", value: "\(manager.preferences.alerts.cycles)")
                }
                Stepper(value: $manager.preferences.alerts.ledFlashes, in: 0...9) {
                    Row(key: "LED flashes", value: "\(manager.preferences.alerts.ledFlashes)")
                }
                Stepper(value: $manager.preferences.alerts.scrollStep, in: 1...9) {
                    Row(key: "Scroll step",
                        value: "\(manager.preferences.alerts.scrollStep * 50) ms")
                }
                Stepper(value: $manager.preferences.alerts.autoReturnCycles, in: 0...9) {
                    Row(key: "Clear after",
                        value: manager.preferences.alerts.autoReturnCycles == 0
                            ? "a button press" : "\(manager.preferences.alerts.autoReturnCycles) cycles")
                }
                Toggle(isOn: $manager.preferences.alerts.soundBeforeDisplay) {
                    Text(theme.label("Finish the sound first"))
                        .font(theme.bodyFont)
                        .foregroundStyle(theme.ink)
                }
                .tint(theme.emphasis)
                Text("The watch has two beep lengths and no pitch control, so patterns vary rhythm rather than note.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                ActionButton(title: "Send settings to watch") {
                    Task { await manager.applyAlertSettings() }
                }
                .disabled(!manager.isReady)
            }

            Panel(title: "Queue") {
                Row(key: "Waiting", value: "\(manager.pendingCount)")
                Text("Notifications that arrive while the watch is away are kept and delivered when it comes back. They expire after five minutes.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    ActionButton(title: "Deliver now") { Task { await manager.flush() } }
                        .disabled(!manager.isReady || manager.pendingCount == 0)
                    ActionButton(title: "Discard") { Task { await manager.discardQueue() } }
                        .disabled(manager.pendingCount == 0)
                }
            }

            Panel(title: "From Shortcuts") {
                Text("Add a Message automation in Shortcuts, set it to Run Immediately, and have it run the Send to Ollee action. That is the only way iOS lets an app see an incoming message.")
                    .font(theme.bodyFont)
                    .foregroundStyle(theme.inkDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct LabeledField: View {
    @Environment(\.theme) private var theme
    let label: String
    @Binding var text: String

    var body: some View {
        HStack {
            Text(theme.label(label))
                .font(theme.bodyFont)
                .foregroundStyle(theme.inkDim)
                .frame(width: 70, alignment: .leading)
            TextField("", text: $text)
                .font(theme.bodyFont)
                .foregroundStyle(theme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.line).frame(height: theme.border)
        }
    }
}
