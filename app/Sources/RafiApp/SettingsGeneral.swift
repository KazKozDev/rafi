import RafiClient
import RafiCore
import SwiftUI

struct SettingsGeneral: View {
    @ObservedObject var state: AppState
    @ViewState private var launchAtLogin = false
    @ViewState private var loginNote: String?

    var body: some View {
        PageSection {
            PageToggle("Launch at login", status: loginNote, isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
                loginNote = state.loginItem.note
            }))
            PageToggle("Show in menu bar", note: state.companion.showsMenuBarIcon ? nil : "Open Rafi from Applications or with its shortcut.",
                       isOn: $state.companion.showsMenuBarIcon)
            PageRow("Appearance") {
                RowSegments("Appearance", selection: $state.companion.appearance,
                            options: CompanionSettings.Appearance.allCases.map { ($0.rawValue.capitalized, $0) })
            }
        }
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            loginNote = launchAtLogin ? state.loginItem.note : nil
        }
    }
}
