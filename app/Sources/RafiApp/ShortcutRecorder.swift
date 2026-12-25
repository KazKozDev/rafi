import AppKit
import RafiClient
import RafiCore
import SwiftUI

/// Shows a shortcut and records a new one: click the field, then press the
/// keys. Esc cancels. A shortcut macOS already uses is refused with the reason;
/// a soft conflict (input source switching) is kept with a warning.
struct ShortcutRecorder: View {
    let name: String
    var current: Shortcut?
    /// The other Rafi shortcuts: a new one must differ from each.
    var others: [Shortcut?]
    var onSet: (Shortcut?) -> Void

    @ViewState private var recording = false
    @ViewState private var monitor: Any?
    @ViewState private var problem: ShortcutRules.Conflict?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: PageLook.besideGap) {
                let removable = current != nil && !recording
                Button { recording ? stop() : start() } label: {
                    Text(recording ? "Press keys…" : current?.display ?? "Record shortcut")
                        .font(T.body).foregroundStyle(current == nil || recording ? P.ink2 : P.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, ButtonLook.padding)
                        .rowControl(width: removable ? PageLook.besideButtonWidth : PageLook.controlWidth, focused: recording)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "Press keys for \(name)" : "\(name), \(current?.display ?? "no shortcut")")
                if removable {
                    Button { problem = nil; onSet(nil) } label: { Image(systemName: "trash") }
                        .buttonStyle(GlyphButton()).help("Remove").accessibilityLabel("Remove \(name) shortcut")
                }
            }
            if let p = problem ?? current.flatMap({ ShortcutRules.conflict($0, others: others.compactMap { $0 }) }) {
                Text(p.message).font(T.caption).foregroundStyle(p.blocking ? P.cutaway : P.hold)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 280, alignment: .trailing)
            }
        }
        .onDisappear { stop() }
        .onReceive(SettingsView.closing) { _ in stop() }
    }

    func start() {
        problem = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let s = Shortcut(keyCode: e.keyCode, modifiers: Shortcut.modifiers(fromFlags: UInt64(e.modifierFlags.rawValue)))
            if s.keyCode == Shortcut.escapeKeyCode && s.modifiers.isEmpty {
                stop()
                return nil
            }
            let c = ShortcutRules.conflict(s, others: others.compactMap { $0 })
            problem = c
            if !(c?.blocking ?? false) { onSet(s) }
            stop()
            return nil  // the recorded keys go nowhere else
        }
    }

    func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}
