import RafiClient
import RafiCore
import SwiftUI

struct SettingsIntelligence: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            PageRow("Model", note: state.engine.about) {
                Picker("Model", selection: Binding(get: { state.provider }, set: state.chooseModel)) {
                    ForEach(BrainLaunch.providers, id: \.name) { Text($0.fullName).tag($0.name) }
                }
                .rowPicker()
            }
            PageRow("Provider") { value(state.engine.keyAccount == nil ? "Ollama on this Mac" : state.provider) }
            if state.engine.keyAccount == nil { PageRow("Setup", note: state.engine.keyHint) { EmptyView() } }
            PageRow("Connection") { value(state.status.word) }
        }
        PageSection("API keys") {
            ForEach(BrainLaunch.providers.filter { $0.keyAccount != nil }, id: \.name) { provider in
                SettingsKeyRow(state: state, provider: provider.name, account: provider.keyAccount ?? "")
            }
        }
    }

    private func value(_ text: String) -> some View { Text(text).foregroundStyle(P.ink2).textSelection(.enabled) }
}
