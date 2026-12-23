import AppKit
import RafiCore

/// The real mouse and keyboard, as a person uses them: the pointer travels to
/// the place, clicks there, and the keys go to the window in front. Every app
/// and web page accepts that, unlike events posted to a process behind.
extension Executor {
    /// How the pointer travels: slow enough to follow by eye, longer for a
    /// longer way, never long enough to wait for.
    static let glideStepMs = 12
    /// `pace` stretches it: Settings > Behavior > Pointer speed.
    static func glideSteps(over distance: Double, pace: Double = 1) -> Int {
        let ms = min(600, 250 + distance / 3) * pace
        return Int(ms) / glideStepMs
    }
    /// A gap between pieces of typed text, so a web page keeps up.
    static let typedPieceMs = 15

    /// Commands that are pointer or key input; the rest take the common path.
    static func usesHands(_ planned: [OSEvent]) -> Bool { planned.contains { $0.kind != .sleep } }

    func hands(_ cmd: Command, planned: [OSEvent], cursor: CGPoint?) -> ExecOutcome {
        func fail(_ why: String, _ note: String? = nil) -> ExecOutcome {
            var out = ExecOutcome(ok: false, error: why, via: "none", planned: planned, cursor: cursor)
            out.localNote = note
            return out
        }
        launchingPath = nil
        let restricted = targetApp != nil && restrictClicksToTarget
        if let cursor, planned.contains(where: { $0.kind == .mouseDown || $0.kind == .scroll }) {
            comeForward(at: cursor)
            stepAside(cursor)
        }
        if restricted, let refused = blockedByAnotherWindow(planned) { return fail(refused.error, refused.localNote) }

        var keysTo: PostTarget?
        var keyGuard: (() -> Bool)?
        if planned.contains(where: Self.isKey) {
            if restricted {
                guard let target = keyTarget() else { releaseAll(); return fail("no_target_app") }
                guard waitFrontmost(target.pid), targetAlive(target) else { releaseAll(); return fail(Self.keysOffTarget) }
                keyGuard = { [unowned self] in self.frontmostPID() == target.pid && self.targetAlive(target) }
                keysTo = .process(target.pid)
            } else if ownWindowHasKeys(), let front = frontmostPID() {
                keysTo = .process(front)  // Rafi's own box is open: the text is not for it
            }
            keysWentTo = keysTo
        }

        let events = Self.paced(planned, from: pointerLocation(), glide: glides, pace: pace)
        let t = clock.now()
        do {
            try postAll(events, to: .system, keysTo: keysTo ?? (held.keys.isEmpty ? nil : keysWentTo), beforeKey: keyGuard)
        } catch is TargetLeftFront {
            return ExecOutcome(ok: false, error: Self.targetChanged, via: "hid-events", postedAt: t, planned: planned, cursor: cursor)
        } catch let refused as RefusedKeys {
            return fail(refused.message)
        } catch {
            return fail("\(error)")
        }
        return ExecOutcome(ok: true, via: "hid-events", postedAt: t, planned: planned, cursor: cursor)
    }

    /// The pointer travels to where the action starts, and long text comes in pieces.
    static func paced(_ planned: [OSEvent], from start: (x: Double, y: Double), glide: Bool, pace: Double = 1) -> [OSEvent] {
        guard glide else { return planned }
        var out: [OSEvent] = []
        if let first = planned.first, first.kind == .mouseMove || first.kind == .mouseDrag, let x = first.x, let y = first.y {
            let steps = glideSteps(over: hypot(x - start.x, y - start.y), pace: pace)
            for step in 1..<steps {
                let t = Double(step) / Double(steps)
                let eased = t * t * (3 - 2 * t)
                out.append(OSEvent(first.kind, x: start.x + (x - start.x) * eased, y: start.y + (y - start.y) * eased,
                                   button: first.button, flags: first.flags))
                out.append(OSEvent(.sleep, ms: glideStepMs))
            }
        }
        for event in planned {
            out.append(event)
            if event.kind == .unicode { out.append(OSEvent(.sleep, ms: typedPieceMs)) }
        }
        return out
    }

    /// Many apps use the first click only to come forward. Bring the app under
    /// the point to the front before the click, so the click itself counts.
    private func comeForward(at point: CGPoint) {
        guard let pid = pointPID(point), pid != frontmostPID(), isRegularApp(pid) else { return }
        bringForward(pid)
        _ = waitFrontmost(pid)  // the click lands on that window either way
    }

    /// Rafi's own windows (the command panel stays open while it works) let
    /// clicks through for a moment, so Rafi clicks what is under them and
    /// can never press its own buttons.
    static func letClicksThrough(at point: CGPoint) {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            defer { done.signal() }
            guard let app = NSApp, let top = NSScreen.screens.first?.frame.maxY else { return }
            let place = NSPoint(x: point.x, y: top - point.y)
            let covering = app.windows.filter {
                $0.isVisible && !$0.ignoresMouseEvents && !($0 is OverlayPanel) && $0.frame.contains(place)
            }
            guard !covering.isEmpty else { return }
            covering.forEach { $0.ignoresMouseEvents = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + stepAsideS) {
                covering.forEach { $0.ignoresMouseEvents = false }
            }
        }
        _ = done.wait(timeout: .now() + stepAsideWaitS)
        usleep(stepAsideSettleUs)  // the window server learns it a moment later
    }
    static let stepAsideS = 1.0
    static let stepAsideWaitS = 0.3
    static let stepAsideSettleUs: useconds_t = 30_000

    private func blockedByAnotherWindow(_ planned: [OSEvent]) -> (error: String, localNote: String?)? {
        let lands = planned.contains { $0.kind == .mouseDown || $0.kind == .scroll || ($0.kind == .mouseUp && $0.x != nil) }
        guard lands else { return nil }
        guard let stack = windowStack() else { return ("no_target_app", nil) }
        guard let off = CaptureSource.offTarget(planned, stack: stack, pointer: pointerLocation()) else { return nil }
        return Self.offTarget(app: targetApp ?? "the target app", blocker: off.blocker)
    }
}
