import Foundation
import RafiClient
import RafiCore
import Testing
@testable import RafiApp

private final class FakeMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    private(set) var running = false
    private(set) var starts = 0
    func start() throws { (running, starts) = (true, starts + 1) }
    func stop() { running = false }

    /// 40 ms at 24 kHz, loud or silent; the first sample carries `tag`.
    func say(_ n: Int, loud: Bool = true, tag: Int16 = 0) {
        for _ in 0..<n {
            var s = [Int16](repeating: loud ? 6000 : 0, count: 960)
            if tag != 0 { s[0] = tag }
            onChunk?(PCMChunker.littleEndian(s))
        }
    }
}

private final class FakeRecognizer: UtteranceRecognizing {
    var onText: ((Int, String, Bool) -> Void)?
    private(set) var utterance = 0
    private(set) var heard = 0
    func begin(_ u: Int) { utterance = u }
    func append(_ pcm: Data) { heard += 1 }
    func end() {}
    func cancel() {}
    func result(_ text: String, final: Bool = false) { onText?(utterance, text, final) }
}

@MainActor private struct Rig {
    let state: AppState
    let mic = FakeMic()
    let recognizer = FakeRecognizer()
    var clock: TimeInterval = 1000

    init(_ name: String, consent: Bool = true) {
        KeychainStore.service = "ai.rafi.voice-tests"
        let suite = "ai.rafi.app.voice-tests.\(name)"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        state = AppState(store: store, mic: mic)
        state.keyIsSaved = { _ in false }
        state.provider = "Alibaba DashScope"
        state.liveProvider = LiveProviders.qwenOmni
        if consent { state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: true))) }
        state.startAudioWatch = { _ in { } }
        state.audioClock = { 1000 }
        state.authorizeListening = { $0(nil) }
        let r = recognizer
        state.makeRecognizer = { _, _ in r }
        state.session = ClientSession(config: SessionConfig())
        state.status = .connected
        state.startStandby()
    }

    /// What would reach the network: replaces the last step before the session.
    func recordSent() -> () -> [Data] {
        final class Box { var sent: [Data] = [] }
        let box = Box()
        state.voiceRouter.send = { box.sent.append($0) }
        return { box.sent }
    }

    func on() { state.liveStateChanged(LiveState(on: true)) }
    func off(_ reason: String?) { state.liveStateChanged(LiveState(on: false, reason: reason)) }
}

@MainActor private func settle() async { for _ in 0..<5 { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) } }

@MainActor @Test func nothingLeavesTheMacInStandby() async {
    let rig = Rig("quiet")
    let sent = rig.recordSent()
    #expect(rig.state.standby && rig.mic.running && !rig.state.live)
    rig.mic.say(40)
    rig.recognizer.result("я вчера ходил в магазин")
    rig.mic.say(30, loud: false)
    rig.recognizer.result("я вчера ходил в магазин", final: true)
    await settle()
    #expect(sent().isEmpty)
    #expect(rig.recognizer.heard > 0, "it was recognised on this Mac")
    #expect(!rig.state.live)
}

@MainActor @Test func theNameOpensLiveAndTheWordsSaidMeanwhileAreSentInOrder() async {
    let rig = Rig("name")
    let sent = rig.recordSent()
    rig.mic.say(200, loud: false)
    rig.mic.say(20, tag: 1)
    rig.recognizer.result("Рафики")
    rig.recognizer.result("Рафики открой")  // a late result opens nothing twice
    await settle()
    #expect(rig.state.live && !rig.state.standby)
    rig.mic.say(10, tag: 2)
    #expect(sent().isEmpty, "Live has not answered yet")
    rig.on()
    rig.mic.say(1, tag: 3)
    let tags = sent().map { PCMFirst.sample($0) }.filter { $0 != 0 && $0 != 6000 }
    #expect(tags == Array(repeating: 1, count: 20) + Array(repeating: 2, count: 10) + [3])
    #expect(sent().count < 70, "not the minutes of silence before the name")
    #expect(rig.mic.starts == 1, "one stream, no gap")
}

private enum PCMFirst {
    static func sample(_ d: Data) -> Int { Int(Int16(bitPattern: UInt16(d[d.startIndex]) | UInt16(d[d.startIndex + 1]) << 8)) }
}

@MainActor @Test func aFinishedRequestReturnsToStandbyAndAFollowUpOpensLiveAgain() async {
    let rig = Rig("follow")
    rig.state.setLive(true)
    rig.on()
    rig.off(AppState.idleReason)
    #expect(rig.state.standby && rig.mic.running && !rig.state.live)
    #expect(rig.state.followUp.isOpen(now: 1000))
    rig.state.followUp.ask(id: "q", mark: 0)
    rig.state.topicAnswered(LiveTopicAnswer(id: "q", onTopic: false))
    #expect(!rig.state.live)
    rig.state.followUp.ask(id: "r", mark: 0)
    rig.state.topicAnswered(LiveTopicAnswer(id: "r", onTopic: true))
    #expect(rig.state.live)
}

@MainActor @Test func escOrStopNeverComesBackByItself() async {
    let rig = Rig("stop")
    rig.state.setLive(true)
    rig.on()
    rig.off(AppState.idleReason)
    rig.state.followUp.ask(id: "q", mark: 0)
    rig.state.stoppedByUser()
    rig.state.topicAnswered(LiveTopicAnswer(id: "q", onTopic: true))
    #expect(!rig.state.live && rig.state.standby)
    rig.state.setLive(true)
    rig.state.setLive(false)
    rig.on()  // the brain finished connecting after Stop
    #expect(!rig.state.live)
    #expect(!rig.state.followUp.isOpen(now: 1000))
}

@MainActor @Test func anErrorIsNotAFinishedRequest() {
    let rig = Rig("error")
    rig.state.setLive(true)
    rig.off(nil)
    #expect(rig.state.standby && !rig.state.followUp.isOpen(now: 1000))
}

@MainActor @Test func aTypedRequestSendsNoSoundAndNothingAfterIt() async {
    let rig = Rig("typed")
    let sent = rig.recordSent()
    rig.state.followUp.open(now: 1000)
    rig.state.sendTyped("открой телеграм", replay: false, over: rig.state.session!)
    rig.on()
    rig.mic.say(20)
    rig.recognizer.result("я говорю с кем-то рядом", final: true)
    #expect(rig.state.typedLive && !rig.state.live && rig.state.standby)
    rig.state.liveStateChanged(LiveState(on: true))  // the brain reconnected
    #expect(rig.state.typedLive && !rig.state.live)
    rig.state.liveTranscript(LiveTranscript(role: "agent", text: "Готово.", final: true))
    rig.off(AppState.idleReason)
    rig.state.taskUpdated(TaskUpdated(taskID: "1", state: "done", title: "открой телеграм", origin: "user"))
    await settle()
    #expect(!rig.state.typedLive && rig.state.standby)
    #expect(!rig.state.followUp.isOpen(now: 1000), "what is said nearby is not checked either")
    #expect(sent().isEmpty)
    #expect(rig.state.answer == "Готово.")
}

@MainActor @Test func theNameJoinsATypedRequestEvenAsItsLiveCloses() async {
    let rig = Rig("join")
    let sent = rig.recordSent()
    rig.state.sendTyped("открой телеграм", replay: false, over: rig.state.session!)
    rig.on()
    rig.mic.say(20, tag: 1)
    rig.recognizer.result("Рафики")
    await settle()
    rig.off(AppState.idleReason)  // sent before the brain saw the voice's request
    #expect(rig.state.live && sent().isEmpty)
    rig.on()
    #expect(sent().filter { PCMFirst.sample($0) == 1 }.count == 20)
}

@MainActor @Test func aCompanyNotAcceptedYetIsAskedAboutBeforeAnySound() async {
    let rig = Rig("consent", consent: false)
    let sent = rig.recordSent()
    var asked = 0
    rig.state.showDisclosure = { asked += 1 }
    rig.mic.say(20)
    rig.recognizer.result("Рафики")
    await settle()
    #expect(asked == 1 && !rig.state.live && rig.state.wantsLive)
    #expect(sent().isEmpty)
}

@MainActor @Test func aRefusedPermissionIsSaidInSettings() {
    let rig = Rig("refused")
    rig.state.stopStandby()
    rig.state.authorizeListening = { $0("Allow Speech Recognition") }
    rig.state.startStandby()
    #expect(!rig.state.standby && rig.state.standbyProblem == "Allow Speech Recognition")
}

@MainActor @Test func aNameNoticedOnlyAtTheEndLosesNoWords() async {
    let rig = Rig("late")
    let sent = rig.recordSent()
    rig.mic.say(150, tag: 1)  // six seconds, the name first
    rig.mic.say(25, loud: false)
    rig.recognizer.result("Рафики, открой телеграм и напиши маме что я еду", final: true)
    await settle()
    rig.on()
    #expect(sent().filter { PCMFirst.sample($0) == 1 }.count == 150)
}

@MainActor @Test func whatWasSaidLongBeforeTheNameIsNotSent() async {
    let rig = Rig("before")
    let sent = rig.recordSent()
    rig.mic.say(150, tag: 1)
    rig.mic.say(100, tag: 2)
    rig.recognizer.result("это личный разговор совсем не для него а теперь рафики открой почту", final: true)
    await settle()
    rig.on()
    #expect(rig.state.live)
    #expect(sent().filter { PCMFirst.sample($0) == 1 }.count < 50)
    #expect(sent().filter { PCMFirst.sample($0) == 2 }.count == 100)
}

@MainActor @Test func spokenWordsAreNotShownButTheAnswerIs() {
    let rig = Rig("quiet")
    rig.state.live = true
    rig.state.liveTranscript(LiveTranscript(role: "agent", text: "Сейчас +5.", final: true))
    #expect(rig.state.answer == "Сейчас +5.")
    rig.state.liveTranscript(LiveTranscript(role: "user", text: "а завтра", final: false))
    #expect(rig.state.answer == nil)
    #expect(rig.state.promptHint == "Ask Rafi…")
}
