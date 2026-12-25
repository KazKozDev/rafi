import RafiClient
import RafiCore
import SwiftUI

struct SettingsIntelligence: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            PageRow("Model", note: state.engine.about) {
                RowMenu("Model", shown: state.engine.fullName, selection: Binding(get: { state.provider }, set: state.chooseModel)) {
                    ForEach(BrainLaunch.providers, id: \.name) { Text($0.fullName).tag($0.name) }
                }
            }
            PageRow("Provider") { Text(state.engine.keyAccount == nil ? "Ollama on this Mac" : state.provider).rowValue() }
            if state.engine.keyAccount == nil { PageRow("Setup", note: state.engine.keyHint) { EmptyView() } }
        }
        PageSection {
            ForEach(BrainLaunch.providers.filter { $0.keyAccount != nil }, id: \.name) { provider in
                SettingsKeyRow(state: state, provider: provider.name, account: provider.keyAccount ?? "")
            }
        }
        PageSection {
            PageRow("Server address") {
                TextField("", text: $state.brainURL).rowField()
                    .accessibilityLabel("Server address").onSubmit { state.connect() }
            }
            PageToggle("Start server automatically", isOn: $state.autoStartBrain)
            // On stops the app's own server first, so off and on is a restart.
            PageToggle("Connection", note: state.status == .connected ? state.brainNote : nil,
                       status: state.status == .connected || state.status == .off ? nil : state.brainNote ?? state.status.word,
                       isOn: Binding(get: { state.status == .connected || state.status == .connecting },
                                     set: { $0 ? state.restartServer() : state.disconnect() }))
        }
    }
}
