import CoreGraphics
import Foundation
import Testing
@testable import RafiClient
@testable import RafiCore

/// A rehearsal (first look, Demo model) must never touch the Mac, and an app
/// opened during a screen session must not lock the session to that app.
struct RehearsalTests {
    final class Effects {
        var opened: [Bool] = []
        var quits = 0
        var copies = 0
    }

    func watch(_ e: Executor) -> Effects {
        let effects = Effects()
        e.performOpen = { _, activate in effects.opened.append(activate); return nil }
        e.performQuit = { _ in effects.quits += 1; return nil }
        e.writeClipboard = { _ in effects.copies += 1; return true }
        e.runningPID = { _ in nil }
        return effects
    }

    let png = Data([0x89, 0x50, 0x4E, 0x47])

    @Test func rehearsalUsesTheRecordingExecutorAndTellsTheBrain() throws {
        var config = SessionConfig()
        config.rehearsal = true
        let s = ClientSession(config: config)
        var sent: [Envelope] = []
        s.connection.sentTap = { sent.append($0) }
        let backend = s.backend(for: WireCommand(cmdID: "c", line: "press a", mode: "background"))
        #expect(backend === s.simulation)
        s.opened()
        #expect(try #require(sent.first).data["rehearsal"]?.bool == true)
    }

    @Test func anOrdinarySessionActsAndDoesNotClaimARehearsal() throws {
        let s = ClientSession(config: SessionConfig())
        var sent: [Envelope] = []
        s.connection.sentTap = { sent.append($0) }
        #expect(s.backend(for: WireCommand(cmdID: "c", line: "press a", mode: "background")) === s.executor)
        s.opened()
        #expect(try #require(sent.first).data["rehearsal"] == nil)
    }

    @Test func rehearsedCommandsHaveNoSideEffects() {
        let e = ClientSession(config: SessionConfig()).simulation
        let effects = watch(e)
        #expect(e.execute(.open(target: "Calculator"), mapping: nil).ok)
        #expect(e.execute(.quit(target: "Calculator"), mapping: nil).ok)
        #expect(e.copyPicture(png).ok)
        #expect(effects.opened.isEmpty && effects.quits == 0 && effects.copies == 0)
    }

    @Test func rehearsedScrollIsOnlyRecorded() {
        let e = ClientSession(config: SessionConfig()).simulation
        e.pointPID = { _ in Issue.record("no app is looked up in a rehearsal"); return nil }
        let m = Mapping(shotW: 1280, shotH: 800, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1280, heightPt: 800, scale: 2))
        let out = e.execute(.click(x: 10, y: 10, button: .left, count: 1), mapping: m)
        #expect(out.ok && out.via == "dry-run" && !out.planned.isEmpty)
    }

    @Test func anOpenedAppDoesNotLockTheScreenSession() {
        let e = Executor(mode: .background, poster: RecordingPoster())
        e.bringsOpenedAppForward = true
        e.pointPID = { _ in 4242 }
        let effects = watch(e)
        #expect(e.execute(.open(target: "Calculator"), mapping: nil).ok)
        #expect(e.targetApp == nil)
        #expect(e.execute(.open(target: "https://example.com"), mapping: nil).ok)
        #expect(e.execute(.open(target: "Downloads"), mapping: nil).ok)
        #expect(e.execute(.quit(target: "TextEdit"), mapping: nil).ok)
        #expect(effects.opened == [true, false, false], "only the app comes forward")
        #expect(e.targetPID(at: CGPoint(x: 5, y: 5)) == 4242, "a click goes to the app under it")
    }

    @Test func privateModeStillOpensOnlyItsApp() {
        let e = Executor(mode: .background, targetApp: "TextEdit", poster: RecordingPoster())
        let effects = watch(e)
        #expect(e.execute(.open(target: "Calculator"), mapping: nil).error == "off_target_app")
        #expect(effects.opened.isEmpty)
    }
}
