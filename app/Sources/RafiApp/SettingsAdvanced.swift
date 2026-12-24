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

/// Plain text without the cards of the other pages: there is nothing to set here.
struct SettingsAbout: View {
    private static let github = URL(string: "https://github.com/KazKozDev")!
    private static let whatItIs = "A voice agent for your Mac. Say what you need: Rafi hears you, looks at the screen and does it with the mouse and keyboard. Say stop at any moment."

    var body: some View {
        Text(Self.whatItIs).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
            line("Version") { Text(Rafi.version).textSelection(.enabled) }
            line("License") { Text("Free for noncommercial use") }
            line("Author") {
                Link(destination: Self.github) { Text("github.com/KazKozDev").underline() }.buttonStyle(.plain)
                    .accessibilityLabel("KazKozDev on GitHub")
            }
        }
    }

    private func line(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        GridRow {
            Text(name).foregroundStyle(P.ink2)
            value().foregroundStyle(P.ink)
        }
    }
}
