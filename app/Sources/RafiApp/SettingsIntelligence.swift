import RafiClient
import RafiCore
import SwiftUI

struct SettingsIntelligence: View {
    @ObservedObject var state: AppState

    var body: some View {
        let selected = state.modelProfile
        PageSection {
            PageRow("Model profile") {
                Picker("Model profile", selection: Binding(get: { selected }, set: { state.applyProfile($0) })) {
                    ForEach(ModelProfile.options) { Text($0.title).tag($0.profile) }
                    if !ModelProfile.options.contains(where: { $0.profile == selected }) {
                        Divider()
                        Text(selected.title).tag(selected)
                    }
                }
                .rowPicker()
            }
            PageRow("Provider") { value(selected.provider == "Local" ? "Ollama on this Mac" : selected.provider) }
            PageRow("Command model") { value(selected.model) }
            PageRow("Realtime model", note: "Hears you and sees the screen while Live is on.") { value(selected.liveTitle) }
            PageRow("Connection") { value(state.status.word) }
        }
        PageSection("API keys") {
            ForEach(BrainLaunch.offered.filter { $0.keyAccount != nil }, id: \.name) { provider in
                SettingsKeyRow(state: state, provider: provider.name, account: provider.keyAccount ?? "")
            }
        }
    }

    private func value(_ text: String) -> some View { Text(text).foregroundStyle(P.ink2).textSelection(.enabled) }
}
