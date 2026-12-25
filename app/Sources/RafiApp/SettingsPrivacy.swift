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
            permission("Screen Recording", permissions.screenRecordingWorks, pane: "Privacy_ScreenCapture",
                       note: "macOS keeps these three: a click opens System Settings.")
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

    /// The switch shows what macOS allows. A click only leads to where it is
    /// changed: the switch turns when that is done.
    private func permission(_ name: String, _ granted: Bool, pane: String, note: String? = nil, grant: (() -> Void)? = nil) -> some View {
        PageToggle(name, note: note, isOn: Binding(get: { granted }, set: { on in
            if on, let grant { grant() } else { PermissionsModel.open(pane) }
        }))
    }

    private var data: some View {
        PageSection {
            PageToggle("Remember recent tasks", note: "Your last \(MemoryStore.maxTasks) requests and stated preferences help with the next one.",
                       isOn: $state.companion.memoryEnabled)
            stored(.memory, note: "Here and below: where the data goes.", clears: .memory, empty: state.memory.contents.isEmpty)
            stored(.history, clears: .history, empty: state.tasks.isEmpty)
        }
        .confirmationDialog(clearing?.rawValue ?? "", isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                            presenting: clearing) { what in
            Button("Clear", role: .destructive) { clear(what) }
        } message: { Text($0.explains) }
    }

    private func stored(_ kind: DataKind, note: String? = nil, clears: Clearing, empty: Bool) -> some View {
        PageRow(kind.rawValue, note: note) {
            HStack(spacing: PageLook.besideGap) {
                Text(goes(kind)).rowValue(width: PageLook.besideButtonWidth).help(goes(kind))
                Button { clearing = clears } label: { Image(systemName: "trash") }
                    .buttonStyle(GlyphButton()).disabled(empty).opacity(empty ? PageLook.disabledOpacity : 1)
                    .help("Clear").accessibilityLabel("Clear \(kind.rawValue.lowercased())")
            }
        }
    }

    private func clear(_ what: Clearing) {
        switch what {
        case .memory: state.clearMemory()
        case .history: state.clearHistory()
        }
    }

    private var processing: some View {
        PageSection {
            ForEach([DataKind.wakeWord, .screen, .voice], id: \.self) { kind in
                PageRow(kind.rawValue) { Text(goes(kind)).rowValue().help(goes(kind)) }
            }
        }
    }

    enum DataKind: String, CaseIterable {
        case memory = "Memory", history = "Task history", wakeWord = "Wake word", screen = "Screen and app text", voice = "Voice after the wake word"
    }

    private func goes(_ kind: DataKind) -> String {
        Self.goes(kind, recipients: state.recipients(), voice: state.notesRecipient, memoryOn: state.companion.memoryEnabled)
    }

    /// Who gets it. Live counts even while it is off: a typed request opens it too.
    static func goes(_ kind: DataKind, recipients: [String], voice: String?, memoryOn: Bool) -> String {
        let here = "This Mac only"
        let away = recipients.isEmpty ? here : recipients.joined(separator: ", ")
        switch kind {
        case .wakeWord, .history: return here
        case .screen: return away
        case .voice: return voice ?? here
        case .memory: return memoryOn ? away : "Not used"
        }
    }
}
