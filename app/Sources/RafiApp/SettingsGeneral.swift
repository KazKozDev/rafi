import RafiClient
import RafiCore
import SwiftUI

struct SettingsGeneral: View {
    @ObservedObject var state: AppState
    let status: SettingsStatus
    @ViewState private var launchAtLogin = false
    @ViewState private var loginNote: String?

    var body: some View {
        PageSection {
            PageToggle("Launch at login", note: loginNote, isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                loginNote = state.loginItem.note
            }))
            PageToggle("Show in menu bar", note: state.companion.showsMenuBarIcon ? nil : "Open Rafi from Applications or with its shortcut.",
                       isOn: $state.companion.showsMenuBarIcon)
            PageRow("Appearance") {
                Picker("Appearance", selection: $state.companion.appearance) {
                    ForEach(CompanionSettings.Appearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .rowSegments()
            }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            loginNote = launchAtLogin ? state.loginItem.note : nil
        }
        PageSection("On-screen assistant") {
            PageToggle("Show Rafi cursor", isOn: $state.showBuddy)
            PageToggle("Follow mouse when idle", isOn: $state.followCursor).disabled(!state.showBuddy)
            PageToggle("Show visual annotations", note: "Arrows, frames and labels Rafi draws over the screen.", isOn: $state.drawingOn)
        }
        PageSection("Status") {
            PageRow("Agent") { value(status.level == .ready ? "Ready" : status.title) }
            PageRow("Active model") { value(state.modelProfile.title) }
            PageRow("Voice") { value(state.voiceOn ? (state.usesQwenLive ? state.liveVoiceName : "On") : "Off") }
        }
    }

    private func value(_ text: String) -> some View { Text(text).foregroundStyle(P.ink2) }
}
