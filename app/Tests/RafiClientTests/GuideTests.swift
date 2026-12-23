import CoreGraphics
import Foundation
import Testing
@testable import RafiClient
@testable import RafiCore

/// Everything offline: no capture, no microphone, no sound, no posted events.
@Suite struct GuideTests {
    let m = Mapping(shotW: 1000, shotH: 500, display: DisplayGeometry(id: 1, x: 100, y: 50, widthPt: 500, heightPt: 250, scale: 2))

    /// `open` posts no OS events; in the one mode it reaches performOpen.
    @Test func openReachesPerformOpenInBackground() {
        #expect(CommandParser.parse(#"open "Safari""#)?.command == .open(target: "Safari"))
        let bg = Executor(mode: .background, poster: RecordingPoster())
        var opened = 0
        bg.resolveOpen = { _ in .app(path: "/Applications/Safari.app") }
        bg.performOpen = { _, _ in opened += 1; return nil }
        #expect(bg.execute(.open(target: "Safari"), mapping: m).ok && opened == 1)
    }

    @Test func showingCommandsRunInBackgroundAndPostNothing() {
        let poster = RecordingPoster()
        let ex = Executor(mode: .background, poster: poster)
        let show: [Command] = [.say(text: "hi"), .pointAt(x: 500, y: 250, label: "Here"), .draw(DrawSpec(shape: .circle, nums: [10, 10, 5])),
                               .draw(DrawSpec(shape: .arrow, nums: [0, 0, 9, 9])), .draw(DrawSpec(shape: .highlight, nums: [1, 1, 9, 9])),
                               .draw(DrawSpec(shape: .pen, nums: [1, 1, 9, 9])), .draw(DrawSpec(shape: .answer, text: "Hi")),
                               .clearInk, .note(text: "x"),
                               .wait(ms: 0)]
        for c in show { #expect(ex.execute(c, mapping: m).ok, "\(c)") }
        let p = ex.execute(.pointAt(x: 500, y: 250, label: "Here"), mapping: m)
        #expect(p.via == "overlay" && p.cursor == CGPoint(x: 350.3, y: 175.3))
        #expect(poster.log.isEmpty && ex.postedCount == 0)
    }

    @MainActor @Test func backgroundSessionRunsAPointLineFromTheWire() async {
        var cfg = SessionConfig()
        cfg.mode = .background
        let s = ClientSession(config: cfg)
        s.latest = m
        var done: [(String, ExecOutcome)] = []
        var marks: [GuideMark] = []
        s.events.commandDone = { c, out in done.append((c.line, out)) }
        s.events.guide = { marks.append($0) }
        s.queue = [WireCommand(cmdID: "c2", line: #"point 500 250 "Search""#, mode: "background")]
        s.pump()  // the point line runs on the executor queue; its outcome comes back on main
        await waitUntil { done.count == 1 }
        #expect(done.count == 1 && done[0].1.ok && done[0].1.via == "overlay")
        #expect(marks == [GuideMark(kind: "point", point: CGPoint(x: 350.3, y: 175.3), rect: CGRect(x: 350.3, y: 175.3, width: 0, height: 0),
                                    label: "Search")])
        #expect(s.executor.postedCount == 0)
        // A line for another mode is not run by this session.
        s.queue = [WireCommand(cmdID: "c3", line: "click 1 1", mode: "guide")]
        s.pump()
        #expect(done.last?.1.error == "mode_unavailable")
        #expect(!cfg.interruptsOnInput)  // the user's own clicks never stop a background answer
    }

    // MARK: Overlay marks and the companion

    @Test func marksUseTheFrameMapping() {
        func near(_ a: CGRect?, _ b: CGRect) -> Bool {
            guard let a else { return false }
            return abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01 && abs(a.height - b.height) < 0.01
        }
        let circle = ClientSession.mark(for: .draw(DrawSpec(shape: .circle, nums: [500, 250, 100])), mapping: m)
        #expect(near(circle?.rect, CGRect(x: 300.3, y: 125.3, width: 100, height: 100)))  // 100 px = 50 pt at 2 px/pt
        let arrow = ClientSession.mark(for: .draw(DrawSpec(shape: .arrow, nums: [0, 0, 999, 499])), mapping: m)
        #expect(arrow?.point == CGPoint(x: 599.8, y: 299.8))
        let hl = ClientSession.mark(for: .draw(DrawSpec(shape: .highlight, nums: [0, 0, 1000, 500])), mapping: m)
        #expect(hl?.rect.map { abs($0.width - 500) < 0.2 && abs($0.height - 250) < 0.2 && abs($0.minX - 100) < 0.2 } == true)
        // `point #N` lands on the element's frame, read again on the client.
        let area = CGRect(x: 200, y: 100, width: 80, height: 20)
        let el = ClientSession.mark(for: .pointElement(n: 1, label: "Search"), mapping: m, area: area, at: CGPoint(x: 240, y: 110))
        #expect(el == GuideMark(kind: "point", point: CGPoint(x: 240, y: 110), rect: area, label: "Search"))
        #expect(ClientSession.mark(for: .clearInk, mapping: nil)?.kind == "clear")
        #expect(ClientSession.mark(for: .click(x: 1, y: 1, button: .left, count: 1), mapping: m) == nil)
    }

    @Test func companionLandsHoldsAndInkFades() {
        let b = BuddyModel()
        let target = CGPoint(x: 640, y: 300)
        b.point(to: target, hold: 3)
        let t0 = BuddyModel.now
        b.advance(pointer: .zero, now: t0 + 1.3)  // the flight is over
        #expect(abs(b.pose.tip.x - 640) < 0.5 && abs(b.pose.tip.y - 300) < 0.5)
        b.advance(pointer: .zero, now: t0 + 2.5)  // held: does not follow the pointer to 0,0
        #expect(abs(b.pose.tip.x - 640) < 0.5)
        b.draw(.init(shape: "label", rect: CGRect(origin: target, size: .zero), color: .blue, until: t0 + 6, text: "Search"))
        b.draw(.init(shape: "circle", rect: CGRect(x: 0, y: 0, width: 10, height: 10), color: .blue, until: t0 + 6,
                     clip: [CGRect(x: 0, y: 0, width: 5, height: 5)]))
        #expect(b.ink.count == 2 && b.ink[0].text == "Search")
        #expect(b.ink[0].opacity(at: t0 + 1) == 1 && b.ink[0].opacity(at: t0 + 5.6) < 1 && b.ink[0].opacity(at: t0 + 6) == 0)
        b.advance(pointer: .zero, now: t0 + 6.1)
        #expect(b.ink.isEmpty)  // faded out and gone
        b.draw(.init(shape: "circle", rect: .zero, color: .blue, until: t0 + 60))
        b.clearInk()
        #expect(b.ink.isEmpty && b.holdUntil == nil)
    }

    @MainActor @Test func escapeClearsInk() {
        let s = ClientSession(config: SessionConfig())
        s.escapePressed()
        // One Esc from the user (not ours) reaches onEscape; our own does not.
        let tap = UserInputTap(clock: SessionClock())
        var escapes = 0
        tap.onEscape = { escapes += 1 }
        tap.handle(ObservedInput(kind: .keyDown, keyCode: 53, userData: 0, time: 1))
        tap.handle(ObservedInput(kind: .keyDown, keyCode: 53, userData: Rafi.eventTag, time: 3))
        tap.handle(ObservedInput(kind: .keyDown, keyCode: 0, userData: 0, time: 5))
        #expect(escapes == 1)
    }

    func waitUntil(_ cond: () -> Bool, timeout: Double = 2) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
}
