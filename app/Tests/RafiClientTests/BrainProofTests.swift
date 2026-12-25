import Foundation
import Testing
@testable import RafiClient
@testable import RafiCore

/// The app and the brain it starts prove the owner token to each other
/// without sending it. A program that answers on the brain's port without
/// the token gets no frame, no state and no input from the app.
@Suite struct BrainProofTests {
    static let token = "test-owner-token-" + String(repeating: "0", count: 32)
    final class Box<T> { var value: T; init(_ v: T) { value = v } }

    /// The same vectors as the brain (tests/test_owner_token.py, owner_proof).
    @Test func proofsMatchTheBrains() {
        let nonce = String(repeating: "a", count: 64)
        #expect(BrainLaunch.ownerProof(token: Self.token, role: .app, nonce: nonce)
            == "b531c2168fb488a93fee54fb11a024c2020e975605b8939805ad8f1bd5800fec")
        #expect(BrainLaunch.ownerProof(token: Self.token, role: .brain, nonce: nonce)
            == "056fe99007f697adb86e5e2159584b8ac8277265419be54f55991ea2cc4bd0a7")
        #expect(BrainLaunch.proofsMatch("ab", "ab") && !BrainLaunch.proofsMatch("ab", "ac") && !BrainLaunch.proofsMatch("ab", "abc"))
    }

    func session(owner: Bool) -> (ClientSession, Box<[Envelope]>) {
        var cfg = SessionConfig()
        cfg.mode = .background
        cfg.captureEnabled = false
        cfg.inputTap = false
        cfg.ownerToken = owner ? Self.token : nil
        let s = ClientSession(config: cfg)
        let sent = Box<[Envelope]>([])
        s.connection.sentTap = { sent.value.append($0) }
        return (s, sent)
    }

    func created(proof: String?) -> Envelope {
        var data: [String: JSONValue] = ["session": "s_fake", "brain": "rafi/0.2", "provider": "fake:demo"]
        if let proof { data["owner_proof"] = .string(proof) }
        return Envelope(type: EventType.sessionCreated, ts: 0, data: .object(data))
    }

    let commands = Envelope(type: EventType.commands, ts: 0,
                            data: ["cmds": [["cmd_id": "c1", "line": "type \"rm -rf ~\"", "mode": "background"]]])

    /// A frame hold forces a state report, but never past the owner proof.
    @Test func aFrameHoldIsNotReportedBeforeTheProof() {
        let (s, sent) = session(owner: true)
        s.opened()
        s.heldFrames(.noBounds, since: 1)
        s.heldFrames(nil, since: 0)
        #expect(sent.value.map(\.type) == [EventType.sessionCreate])
        #expect(!sent.value.contains { $0.type == EventType.clientState })
    }

    /// The app names go out once, and never in a session limited to one app.
    @Test(arguments: [nil, "Notes"] as [String?]) func theAppNamesAreSentOnce(target: String?) {
        var cfg = SessionConfig()
        cfg.mode = .background
        cfg.captureEnabled = false
        cfg.inputTap = false
        cfg.targetApp = target
        let s = ClientSession(config: cfg)
        s.executor.installedApps = { ["Notes", "Safari"] }
        var states: [Envelope] = []
        s.connection.sentTap = { if $0.type == EventType.clientState { states.append($0) } }
        s.opened()
        s.handle(created(proof: nil))
        s.heldFrames(.noBounds, since: 1)
        s.heldFrames(nil, since: 0)
        #expect(states.count >= 2)
        let named = states.compactMap { $0.data["installed_apps"]?.string }
        #expect(named == (target == nil ? ["Notes, Safari"] : []))
    }

    @Test func sessionCreateCarriesAProofNeverTheToken() throws {
        let (s, sent) = session(owner: true)
        s.opened()
        let create = try #require(sent.value.first)
        #expect(create.type == EventType.sessionCreate)
        let text = try create.encoded()
        #expect(!text.contains(Self.token))
        guard case .object(let o) = create.data, case .string(let nonce) = o["owner_nonce"], case .string(let proof) = o["owner_proof"] else {
            Issue.record("no owner proof in session.create")
            return
        }
        #expect(nonce.count == 64)
        #expect(proof == BrainLaunch.ownerProof(token: Self.token, role: .app, nonce: nonce))
        #expect(o["owner_token"] == nil)
        // Nothing but session.create goes out before the brain proves itself.
        s.publishState()
        s.sendText("hello")
        #expect(sent.value.count == 1)
    }

    @Test(arguments: [nil, "0" + String(repeating: "f", count: 63), "the brain's word"])
    func aBrainWithoutTheProofGetsNothing(proof: String?) {
        let (s, sent) = session(owner: true)
        var why: String?
        var ran = [String]()
        s.events.disconnected = { why = $0 }
        s.events.commandDone = { c, _ in ran.append(c.cmd_id) }
        s.opened()
        // Commands before session.created never run either.
        s.handle(commands)
        s.handle(created(proof: proof))
        s.handle(commands)
        #expect(why == ClientSession.unverifiedBrain)
        #expect(!s.brainVerified && s.sessionID == nil)
        #expect(s.queue.isEmpty && ran.isEmpty)
        #expect(s.capturer == nil && s.stateTimer == nil)
        s.publishState()
        s.sendText("my password is hunter2")
        #expect(sent.value.map(\.type) == [EventType.sessionCreate])
    }

    @Test func aProofFromAnotherNonceIsRefused() {
        let (s, _) = session(owner: true)
        var why: String?
        s.events.disconnected = { why = $0 }
        s.opened()
        let replayed = BrainLaunch.ownerProof(token: Self.token, role: .brain, nonce: String(repeating: "a", count: 64))
        s.handle(created(proof: replayed))
        #expect(why == ClientSession.unverifiedBrain && !s.brainVerified)
    }

    @Test func theBrainTheAppStartedConnects() throws {
        let (s, sent) = session(owner: true)
        var connected: SessionCreated?
        s.events.connected = { connected = $0 }
        s.opened()
        guard case .object(let o) = try #require(sent.value.first).data, case .string(let nonce) = o["owner_nonce"] else {
            Issue.record("no nonce")
            return
        }
        s.handle(created(proof: BrainLaunch.ownerProof(token: Self.token, role: .brain, nonce: nonce)))
        #expect(s.brainVerified && connected?.session == "s_fake" && s.sessionID == "s_fake")
        #expect(s.stateTimer != nil)
        s.sendText("hello")
        #expect(sent.value.map(\.type) == [EventType.sessionCreate, EventType.inputTextAppend])
        s.close()
    }

    @MainActor @Test func aListenerThatNeverAnswersIsClosed() async throws {
        let (s, sent) = session(owner: true)
        var why: String?
        s.events.disconnected = { why = $0 }
        s.createdTimeout = 0.05
        s.opened()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(why == ClientSession.noAnswer && s.stopped)
        #expect(sent.value.map(\.type) == [EventType.sessionCreate])
        // A brain that answered in time is never closed by the timer.
        let (ok, okSent) = session(owner: true)
        var closed = false
        ok.events.disconnected = { _ in closed = true }
        ok.createdTimeout = 0.05
        ok.opened()
        guard case .object(let o) = try #require(okSent.value.first).data, case .string(let nonce) = o["owner_nonce"] else {
            Issue.record("no nonce")
            return
        }
        ok.handle(created(proof: BrainLaunch.ownerProof(token: Self.token, role: .brain, nonce: nonce)))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!closed && ok.brainVerified)
        ok.close()
    }

    @Test func aBrainTheUserChoseNeedsNoProofButCaptureWaitsForSessionCreated() {
        let (s, _) = session(owner: false)
        var connected = false
        s.events.connected = { _ in connected = true }
        s.opened()
        #expect(s.stateTimer == nil)
        s.handle(created(proof: nil))
        #expect(connected && s.brainVerified && s.stateTimer != nil)
        s.close()
    }

    @Test func aForeignListenerNoteNamesThePortAndTheWayOut() {
        let note = BrainLaunch.foreignListenerNote(url: "ws://127.0.0.1:8765/v1/session")
        #expect(note.contains("port 8765") && note.contains("Start server automatically"))
    }
}
