import Foundation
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
        let ex = Executor(mode: .background, poster: RecordingPoster())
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
        let ex = Executor(mode: .background, poster: RecordingPoster())
        var calls = 0
        let cmd = Command.click(x: 1, y: 2, button: .left, count: 1)
        let out = ex.checkedInput(cmd) {
            calls += 1
            return ExecOutcome(ok: true, via: "hid-events")
        }
        #expect(out.observed["verify"] == "screen" && calls == 1)
        ex.mode = .background
        let again = ex.checkedInput(cmd) { ExecOutcome(ok: true, via: "ax-press") }
        #expect(again.observed["verify"] == "screen")
    }

    @Test func noFieldDoesNotClaimSuccessfulTyping() {
        let ex = Executor(mode: .background, poster: RecordingPoster())
        ex.frontmostPID = { nil }
        let result = ex.checkedInput(.type(text: "example")) { ExecOutcome(ok: true, via: "hid-events") }
        #expect(!result.ok && result.error == "type_unverified")
    }

    @Test func textInAFieldThePageOpenedMeanwhileCounts() {
        let was = AXNode.application(pid: 1), now = AXNode.application(pid: 2)
        func field(_ value: String, secure: Bool = false) -> Executor.AXTextField {
            Executor.AXTextField(isSecure: secure, readValue: { value }, isSettable: { _ in false }, set: { _, _ in false })
        }
        #expect(Executor.typedElsewhere("word", was: was, now: now, field: field("a word")))
        #expect(Executor.typedElsewhere("word", was: nil, now: now, field: field("word")))
        #expect(!Executor.typedElsewhere("word", was: now, now: now, field: field("word")))
        #expect(!Executor.typedElsewhere("word", was: was, now: now, field: field("other")))
        #expect(!Executor.typedElsewhere("word", was: was, now: now, field: field("word", secure: true)))
    }

    @Test func textTypedOverASelectionThatHeldItAlreadyCounts() {
        func typed(_ was: NSRange?, _ now: NSRange?, _ value: String) -> Bool {
            Executor.typedAtCaret("site.org", was: was, now: now, value: value)
        }
        let all = NSRange(location: 0, length: 20), end = NSRange(location: 8, length: 0)
        #expect(typed(all, end, "site.org"))
        #expect(typed(all, NSRange(location: 8, length: 5), "site.org/news"), "a completion, selected behind the caret")
        #expect(typed(NSRange(location: 3, length: 0), NSRange(location: 11, length: 0), "go site.org"))
        #expect(!typed(all, all, "https://site.org/abc"), "nothing was typed")
        #expect(!typed(end, end, "site.org"), "the caret did not move")
        #expect(!typed(all, end, "other.org"))
        #expect(!typed(all, end, "site"), "a caret behind the end of the text")
        #expect(!typed(nil, end, "site.org") && !typed(all, nil, "site.org"))
    }
}
