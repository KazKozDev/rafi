import Testing
@testable import RafiClient
import RafiCore

@Suite struct ActionVerificationTests {
    @Test func launchOnlyRetriesActivation() {
        var attempts = 0
        func launch(_ running: Bool, _ drive: Bool, _ succeeds: Bool) -> String? {
            let start = attempts
            return Executor.verifyLaunch(activate: drive, running: { running },
                                         active: { succeeds && attempts > start },
                                         bringForward: { attempts += 1 }, timeout: 0)
        }
        #expect(launch(false, true, true) == "open_not_running")
        #expect(launch(true, false, false) == nil)
        #expect(attempts == 0)
        #expect(launch(true, true, true) == nil)
        #expect(attempts == 1)
        #expect(launch(true, true, false) == "open_not_frontmost")
        #expect(attempts == 2)
    }

    @Test func appSwitchNeedsANewPID() {
        let ex = Executor(mode: .drive, poster: RecordingPoster())
        ex.frontmostWait = 0
        var pid: Int32? = 100
        ex.frontmostPID = { pid }
        let cmd = Command.press(keys: ["cmd", "tab"])
        let sent = ExecOutcome(ok: true, via: "hid-events")
        #expect(ex.checkedInput(cmd) { sent }.error == "switch_unverified")
        let switched = ex.checkedInput(cmd) { pid = 200; return sent }
        #expect(switched.ok)
        let missing = ex.checkedInput(cmd) { pid = nil; return sent }
        #expect(missing.error == "switch_unverified")
    }

    @Test func clickNeedsEvidenceAndNeverReplays() {
        let ex = Executor(mode: .drive, poster: RecordingPoster())
        var calls = 0
        let cmd = Command.click(x: 1, y: 2, button: .left, count: 1)
        let out = ex.checkedInput(cmd) {
            calls += 1
            return ExecOutcome(ok: true, via: "hid-events")
        }
        #expect(out.observed["verify"] == "screen" && calls == 1)
        ex.mode = .dryRun
        let dry = ex.checkedInput(cmd) { ExecOutcome(ok: true, via: "dry-run") }
        #expect(dry.observed["verify"] == nil)
    }

    @Test func noFieldDoesNotClaimSuccessfulTyping() {
        let ex = Executor(mode: .drive, poster: RecordingPoster())
        ex.frontmostPID = { nil }
        let result = ex.checkedInput(.type(text: "example")) { ExecOutcome(ok: true, via: "hid-events") }
        #expect(!result.ok && result.error == "type_unverified")
    }
}
