import RafiClient
import SwiftUI

/// The orb in the command panel, driven by what Rafi is doing.
struct OrbBar: NSViewRepresentable {
    @ObservedObject var state: AppState
    var moved: () -> Void
    var menu: () -> NSMenu?
    /// It is a circle again.
    var closed: () -> Void
    /// Something is written in its shape; `flat` when that room is free again.
    var card = false
    var flat: () -> Void = {}

    func makeNSView(context: Context) -> OrbView {
        let v = OrbView()
        update(v)
        return v
    }
    func updateNSView(_ v: OrbView, context: Context) { update(v) }

    private func update(_ v: OrbView) {
        v.actions = OrbActions(press: { state.orbPressed() }, open: { state.commandOpen = true }, close: { state.commandOpen = false },
                               closed: closed, flat: flat, submit: { state.submitDraft() }, type: { state.draft = $0 },
                               moved: moved, menu: menu, level: { [model = state.overlay.model] in model.micLevel },
                               pointer: { [model = state.overlay.model] in model.visible ? model.pose.tip.x : NSEvent.mouseLocation.x })
        v.show(mode: state.orbMode, hears: state.live, card: card, text: state.draft, hint: state.promptHint, help: state.orbHelp)
    }
}

extension AppState {
    private var working: Bool { current != nil || typedLive }

    var orbMode: OrbMode {
        if commandOpen { return .open }
        if working { return .working }
        return live ? .listening : .idle
    }

    var orbHelp: String {
        if working { return live ? "Listening: say what to change, or click to stop" : "Click to stop" }
        if live { return "Listening. Click to stop listening" }
        return "\(liveActionTitle)\nDouble-click to type"
    }

    /// One click: stop what is going on, else start to listen.
    func orbPressed() {
        guard working || live else { return setLive(true) }
        if working { stop() }
        if live { setLive(false) }
    }

    /// A request that could not be sent keeps the field and its text.
    func submitDraft() {
        if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { ask(draft) }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { commandOpen = false }
    }
}
