import AppKit
import ApplicationServices
import RafiCore

extension Executor {
    /// Check local state on the serial executor queue. Only the result of
    /// the check goes on the wire, never the field contents or window title.
    static func eventually(_ seconds: TimeInterval, _ check: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if check() { return true }
            if ProcessInfo.processInfo.systemUptime >= end { return false }
            Thread.sleep(forTimeInterval: 0.025)
        } while true
    }

    static func verifyLaunch(activate: Bool, running: () -> Bool, active: () -> Bool,
                             bringForward: () -> Void, timeout: TimeInterval = 0.6) -> String? {
        guard running() else { return "open_not_running" }
        guard activate else { return nil }
        if eventually(timeout, active) { return nil }
        guard running() else { return "open_not_running" }
        // Bringing the same process forward is safe to repeat. Opening a
        // second copy could create another window or another document.
        bringForward()
        return eventually(timeout, active) ? nil : "open_not_frontmost"
    }

    static func unverified(_ result: ExecOutcome, _ error: String) -> ExecOutcome {
        var out = result
        out.ok = false
        out.error = error
        return out
    }

    func checkedInput(_ command: Command, element: AXNode? = nil, perform: () -> ExecOutcome) -> ExecOutcome {
        guard mode == .drive || mode == .background else { return perform() }
        switch command {
        case .press(let keys) where keys.contains("cmd") && keys.contains("tab") && held.isEmpty:
            let before = frontmostPID()
            let out = perform()
            guard out.ok else { return out }
            guard let before, Self.eventually(frontmostWait, {
                self.frontmostPID().map { $0 != before } ?? false
            }) else { return Self.unverified(out, "switch_unverified") }
            return out
        case .press(let keys) where keys.contains("cmd") && keys.contains("`") && held.isEmpty:
            let pid = mode == .background ? targetPID(at: nil) : frontmostPID()
            let app = pid.map { AXNode.application(pid: $0) }
            let before = app?.node(kAXFocusedWindowAttribute)
            let out = perform()
            guard out.ok else { return out }
            guard let before, Self.eventually(frontmostWait, {
                guard let after = app?.node(kAXFocusedWindowAttribute) else { return false }
                return !CFEqual(before.element, after.element)
            }) else { return Self.unverified(out, "switch_unverified") }
            return out
        case .type(let text), .typeElement(_, let text):
            let node = element ?? (mode == .background ? targetPID(at: nil) : frontmostPID())
                .flatMap { AXNode.application(pid: $0).focused }
            let field = node.map(AXTextField.init)
            let before = field?.isSecure == false ? field?.readValue() : nil
            let out = perform()
            guard out.ok else { return out }
            guard let field, !field.isSecure else { return Self.unverified(out, "type_unverified") }
            // These paths already read back the exact AX write.
            if out.via == "ax-insert" || out.via == "ax-value" { return out }
            guard let before, waitForAXInsert(text, before: before, field: field, requireCountIncrease: true) != nil
            else { return Self.unverified(out, "type_unverified") }
            return out
        case .click, .double, .pressElement, .focusElement:
            var out = perform()
            guard out.ok else { return out }
            if out.via == "ax-focus" || command.verb == "focus" {
                guard let target = element ?? lastFocused, Self.eventually(frontmostWait, {
                    guard let focused = AXNode.application(pid: target.pid).focused else { return false }
                    return CFEqual(target.element, focused.element)
                }) else { return Self.unverified(out, "focus_unverified") }
            } else {
                // A posted click alone says nothing about its effect. The brain
                // owns the timestamped frame ring, including frames in flight.
                out.observed["verify"] = "screen"
            }
            return out
        default: return perform()
        }
    }
}
