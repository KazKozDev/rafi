import RafiClient
import RafiCore
import SwiftUI

struct SettingsPrivacy: View {
    /// What a click is about to delete.
    enum Clearing: String {
        case history = "Clear task history?", memory = "Clear memory?"

        var explains: String {
            switch self {
            case .history: return "The list of finished tasks is deleted from this Mac."
            case .memory: return "The recent requests and preferences Rafi remembers are deleted from this Mac."
            }
        }
    }

    @ObservedObject var state: AppState
    let permissions: InputReadiness.Permissions
    let refresh: () -> Void
    @StateObject private var mic = MicrophonePermission()
    @ViewState private var clearing: Clearing?

    var body: some View {
        access
        data
        processing
    }

    private var access: some View {
        PageSection {
            permission("Screen Recording", permissions.screenRecordingWorks, pane: "Privacy_ScreenCapture")
            permission(ControlPermission.name(), permissions.accessibility, pane: "Privacy_Accessibility")
            permission("Microphone", permissions.microphone == .allowed, pane: "Privacy_Microphone") {
                Task {
                    await mic.resolve { PermissionsModel.open("Privacy_Microphone") }
                    refresh()
                }
            }
            .disabled(mic.requesting)
        }
    }

    private func permission(_ name: String, _ granted: Bool, pane: String, grant: (() -> Void)? = nil) -> some View {
        PageRow(name) {
            if granted {
                HStack(spacing: 6) {
                    Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(P.landed)
                    Menu { Button("Open System Settings") { PermissionsModel.open(pane) } } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.button).buttonStyle(GlyphButton()).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Manage \(name)")
                }
            } else {
                Button("Grant Access") { grant?() ?? PermissionsModel.open(pane) }.accessibilityLabel("Grant \(name) access")
            }
        }
    }

    private var data: some View {
        PageSection {
            PageToggle("Remember recent tasks", note: "Your last \(MemoryStore.maxTasks) requests and stated preferences help with the next one.",
                       isOn: $state.companion.memoryEnabled)
            PageRow("Memory") { Button("Clear") { clearing = .memory }.accessibilityLabel("Clear memory").disabled(state.memory.contents.isEmpty) }
            PageRow("Task history") { Button("Clear") { clearing = .history }.accessibilityLabel("Clear task history").disabled(state.tasks.isEmpty) }
        }
        .confirmationDialog(clearing?.rawValue ?? "", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                            presenting: clearing) { what in
            Button("Clear", role: .destructive) { clear(what) }
        } message: { Text($0.explains) }
    }

    private func clear(_ what: Clearing) {
        switch what {
        case .memory: state.clearMemory()
        case .history: state.clearHistory()
        }
    }

    private var processing: some View {
        PageSection {
            ForEach(Self.routes(recipients: state.recipients(), voice: state.notesRecipient, memoryOn: state.companion.memoryEnabled), id: \.what) { route in
                PageRow(route.what, note: route.what == Self.firstRoute ? "This row and the ones below: where the data goes." : nil) { Text(route.goes).foregroundStyle(P.ink2).multilineTextAlignment(.trailing) }
            }
        }
    }

    private static let firstRoute = "Wake word"

    /// Live counts even while it is off: a typed request opens it too.
    static func routes(recipients: [String], voice: String?, memoryOn: Bool) -> [(what: String, goes: String)] {
        let here = "This Mac only"
        let away = recipients.isEmpty ? here : recipients.joined(separator: "\n")
        return [(firstRoute, here), ("Screen and app text", away), ("Voice after the wake word", voice ?? here),
                ("Remembered tasks", memoryOn ? away : "Not used"), ("Task history", here)]
    }
}
