import AppKit
import RafiClient
import RafiCore
import SwiftUI

struct SettingsAdvanced: View {
    @ObservedObject var state: AppState
    @ViewState private var reportNote: String?

    var body: some View {
        PageSection("Server") {
            PageRow("Address") {
                TextField("", text: $state.brainURL).textFieldStyle(.roundedBorder).frame(width: 230)
                    .accessibilityLabel("Server address").onSubmit { state.connect() }
            }
            PageToggle("Start automatically", isOn: $state.autoStartBrain)
            PageRow("Connection", note: state.brainNote) {
                HStack(spacing: 10) {
                    Text(state.status.word).foregroundStyle(state.status == .connected ? P.landed : P.ink2)
                    // A server the app started is restarted, which reconnects too; another one is only reached again.
                    if state.brainIsRunning() {
                        Button("Restart") { state.restartServer() }.accessibilityLabel("Restart server").disabled(state.status == .connecting)
                    } else {
                        Button("Reconnect") { state.connect() }.disabled(state.status == .connecting)
                    }
                }
            }
        }
        PageSection("Diagnostics") {
            PageRow("Logs") { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.brain.logURL]) } }
            PageRow("Diagnostic report", note: reportNote ?? "Versions, permissions and the latest logs, without your keys.") {
                Button("Copy") { reportNote = state.copyReport() ? "Copied. Read it before you share it." : "Could not copy." }
                    .accessibilityLabel("Copy diagnostic report")
            }
        }
    }
}

struct SettingsAbout: View {
    @ObservedObject var state: AppState

    var body: some View {
        PageSection {
            PageRow("Version") { Text(Rafi.version).foregroundStyle(P.ink2).textSelection(.enabled) }
            PageRow("License") { Text("Free for noncommercial use").foregroundStyle(P.ink2) }
            PageRow("Setup") { Button("Run again") { state.runOnboarding() }.accessibilityLabel("Run setup again") }
        }
    }
}
