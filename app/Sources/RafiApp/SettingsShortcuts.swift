import RafiClient
import RafiCore
import SwiftUI

struct SettingsShortcuts: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            recorder("Open Rafi", \.open, note: state.openShortcutNote)
            recorder("Start or stop voice", \.voice)
            recorder("Hide assistant", \.hide)
        }
        PageSection("Emergency stop") {
            PageRow("Stop everything", icon: "exclamationmark.octagon.fill", note: "Always on.") { Keycap(text: "Esc Esc", lit: true) }
            recorder("Another stop shortcut", \.stop)
        }
        if let note = state.shortcutNote { Text(note).font(T.caption).foregroundStyle(P.hold) }
        HStack {
            Spacer()
            Button("Restore Defaults") { state.companion = state.companion.withStandardShortcuts() }
                .disabled(state.companion == state.companion.withStandardShortcuts())
        }
    }

    private func recorder(_ name: String, _ path: WritableKeyPath<CompanionSettings, Shortcut?>, note: String? = nil) -> some View {
        let current = state.companion[keyPath: path]
        return PageRow(name, note: note) {
            ShortcutRecorder(name: name, current: current, others: state.companion.shortcuts.filter { $0 != current }) {
                state.companion[keyPath: path] = $0
            }
        }
    }
}
