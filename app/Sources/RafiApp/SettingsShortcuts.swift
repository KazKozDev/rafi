import RafiClient
import RafiCore
import SwiftUI

struct SettingsShortcuts: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            recorder("Open Rafi", \.open, status: state.openShortcutNote)
            recorder("Start or stop voice", \.voice)
            recorder("Hide assistant", \.hide)
            PageRow("Stop everything") { Text("Esc Esc").foregroundStyle(P.ink2) }
        }
        if let note = state.shortcutNote { Text(note).font(T.caption).foregroundStyle(P.hold) }
    }

    private func recorder(_ name: String, _ path: WritableKeyPath<CompanionSettings, Shortcut?>, status: String? = nil) -> some View {
        let current = state.companion[keyPath: path]
        return PageRow(name, status: status) {
            ShortcutRecorder(name: name, current: current, others: state.companion.shortcuts.filter { $0 != current }) {
                state.companion[keyPath: path] = $0
            }
        }
    }
}
