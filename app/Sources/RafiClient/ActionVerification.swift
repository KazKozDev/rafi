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

    private func clickedField(at point: CGPoint) -> Bool {
        guard let pid = targetPID(at: point), let field = AXNode.application(pid: pid).focused,
              field.isText, let frame = field.frame else { return false }
        return frame.contains(point)
    }

    /// The text shows in a field that was not the focused one before typing.
    static func typedElsewhere(_ text: String, was: AXNode?, now: AXNode, field: AXTextField) -> Bool {
        if let was, CFEqual(was.element, now.element) { return false }
        guard !text.isEmpty, !field.isSecure, let value = field.readValue() else { return false }
        return normalizeAXText(value).contains(normalizeAXText(text))
    }

    /// The caret moved from where the text went in to right behind it: typed,
    /// also over a selection that held the same text, or with a browser's
    /// completion after it.
    static func typedAtCaret(_ text: String, was: NSRange?, now: NSRange?, value: String) -> Bool {
        let length = text.utf16.count, value = value as NSString
        guard length > 0, let was, let now, now.location == was.location + length, now.location <= value.length
        else { return false }
        return normalizeAXText(value.substring(with: NSRange(location: was.location, length: length))) == normalizeAXText(text)
    }

    func checkedInput(_ command: Command, element: AXNode? = nil, perform: () -> ExecOutcome) -> ExecOutcome {
        if simulated { return perform() }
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
            let pid = targetPID(at: nil)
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
            let app = targetPID(at: nil).map { AXNode.application(pid: $0) }
            // A click just before may still be opening the field.
            if element == nil, let app { _ = Self.eventually(fieldWait) { app.focused?.isText ?? false } }
            let node = element ?? app?.focused
            let field = node.map(AXTextField.init)
            let before = field?.isSecure == false ? field?.readValue() : nil
            let caret = field?.isSecure == false ? field?.readRange() : nil
            let out = perform()
            guard out.ok else { return out }
            if let field, field.isSecure { return Self.unverified(out, "type_unverified") }
            // These paths already read back the exact AX write.
            if out.via == "ax-insert" || out.via == "ax-value" { return out }
            if let field, let before,
               waitForAXValue(field, matching: {
                   Self.didAXInsert(text, before: before, after: $0, requireCountIncrease: true)
                       || Self.typedAtCaret(text, was: caret, now: field.readRange(), value: $0)
               }) != nil { return out }
            // The page may have moved the text to a field it opened meanwhile.
            guard element == nil, let now = app?.focused, now.isText,
                  Self.typedElsewhere(text, was: node, now: now, field: AXTextField(now))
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
                // A real click on a field that now has the caret did its work,
                // even when the picture is the same (it had it before).
                if out.via == "hid-events", let point = out.cursor, clickedField(at: point) { return out }
                // A posted click alone says nothing about its effect. The brain
                // owns the timestamped frame ring, including frames in flight.
                out.observed["verify"] = "screen"
            }
            return out
        default: return perform()
        }
    }
}
