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
        HistoryStore.enabled = false  // never the user's own history
        let suite = "ai.rafi.app.voice-tests.\(name)"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        state = AppState(store: store, mic: mic)
        state.keyIsSaved = { _ in false }
        state.provider = "Alibaba DashScope"
        if consent { state.consent = Disclosure.Consent(accepted: Set(state.recipients())) }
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
    rig.recognizer.result("Рафи")
    rig.recognizer.result("Рафи открой")  // a late result opens nothing twice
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

@MainActor @Test func theVoiceJoinsATypedRequestEvenAsItsLiveCloses() async {
    let rig = Rig("join")
    let sent = rig.recordSent()
    rig.state.sendTyped("открой телеграм", replay: false, over: rig.state.session!)
    rig.on()
    rig.state.setLive(true)
    rig.mic.say(20, tag: 1)
    rig.off(AppState.idleReason)  // sent before the brain saw the voice's request
    #expect(rig.state.live && sent().isEmpty)
    rig.on()
    #expect(sent().filter { PCMFirst.sample($0) == 1 }.count == 20)
}

@MainActor @Test func theOrbComesUpWhenTheNameIsHeard() async {
    let rig = Rig("orb")
    var shown = 0
    rig.state.showOrb = { shown += 1 }
    rig.mic.say(20)
    rig.recognizer.result("графи")
    await settle()
    #expect(shown == 0, "it is not the name")
    rig.mic.say(30, loud: false)
    rig.mic.say(20)
    rig.recognizer.result("Рафи")
    await settle()
    #expect(rig.state.live && shown == 1)
}

@MainActor @Test func theNameIsHeardDuringATaskButNotWhileRafiSpeaks() async {
    let rig = Rig("rest")
    var speaking = false
    rig.state.isSpeaking = { speaking }
    func nameIsHeard() async -> Bool {
        let before = rig.recognizer.heard
        rig.mic.say(30, loud: false)
        rig.mic.say(20)
        rig.recognizer.result("Рафи")
        await settle()
        defer { if rig.state.live { rig.state.setLive(false) } }
        return rig.state.live && rig.recognizer.heard > before
    }
    rig.state.brainSession = "s"
    rig.state.taskUpdated(TaskUpdated(taskID: "1", state: "active", title: "открой почту"))
    #expect(await nameIsHeard(), "the user may correct or stop the task")
    rig.state.taskUpdated(TaskUpdated(taskID: "1", state: "done", title: "открой почту"))
    speaking = true
    rig.state.updateListening()
    #expect(await !nameIsHeard(), "it would hear itself")
    speaking = false
    rig.state.updateListening()
    #expect(await nameIsHeard(), "the work is over")
    rig.state.sendTyped("открой телеграм", replay: false, over: rig.state.session!)
    rig.on()
    #expect(await !nameIsHeard(), "a typed request is being answered")
    rig.off(AppState.idleReason)
    #expect(await nameIsHeard())
}

@MainActor @Test func aNameHalfHeardBeforeRafiSpokeOpensNothing() async {
    let rig = Rig("late-rest")
    rig.mic.say(20)
    rig.state.isSpeaking = { true }
    rig.state.updateListening()
    rig.recognizer.result("Рафи")
    await settle()
    #expect(!rig.state.live)
}

@MainActor @Test func aCompanyNotAcceptedYetIsAskedAboutBeforeAnySound() async {
    let rig = Rig("consent", consent: false)
    let sent = rig.recordSent()
    var asked = 0
    rig.state.showDisclosure = { asked += 1 }
    rig.mic.say(20)
    rig.recognizer.result("Рафи")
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
    rig.recognizer.result("Рафи, открой телеграм и напиши маме что я еду", final: true)
    await settle()
    rig.on()
    #expect(sent().filter { PCMFirst.sample($0) == 1 }.count == 150)
}

@MainActor @Test func whatWasSaidLongBeforeTheNameIsNotSent() async {
    let rig = Rig("before")
    let sent = rig.recordSent()
    rig.mic.say(150, tag: 1)
    rig.mic.say(100, tag: 2)
    rig.recognizer.result("это личный разговор совсем не для него а теперь рафи открой почту и закрой окно", final: true)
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

@MainActor @Test func theChosenVoiceIsKeptAndAnUnknownOneIsNot() {
    let store = UserDefaults(suiteName: "ai.rafi.app.voice-tests.choice")!
    store.removePersistentDomain(forName: "ai.rafi.app.voice-tests.choice")
    #expect(AppState(store: store).liveVoiceName == LiveVoice.standard)
    AppState(store: store).liveVoiceName = "Andre"
    #expect(AppState(store: store).liveVoiceName == "Andre")
    store.set("Ethan", forKey: "liveVoiceName")
    #expect(AppState(store: store).liveVoiceName == LiveVoice.standard)
    #expect(LiveVoice.all.contains { $0.kind == .male })
}

@MainActor @Test func withContinuousConversationOffTheNameIsAlwaysNeeded() {
    let rig = Rig("no-follow-up")
    rig.state.companion.followUp = nil
    rig.state.setLive(true)
    rig.on()
    rig.off(LiveState.finished)
    #expect(rig.state.standby && !rig.state.followUp.isOpen(now: 1000))
}

@MainActor @Test func turningContinuousConversationOffEndsItAtOnce() {
    let rig = Rig("follow-up-off")
    rig.state.followUp.open(now: 1000)
    rig.state.companion.voiceVolume = 0.5
    #expect(rig.state.followUp.isOpen(now: 1000), "another setting leaves it open")
    rig.state.companion.followUp = nil
    #expect(!rig.state.followUp.isOpen(now: 1000))
}

@MainActor @Test func aMicrophoneTestSendsNothingAndClosesWhatItOpened() async {
    let rig = Rig("mic-test")
    let sent = rig.recordSent()
    rig.state.startMicTest()
    rig.mic.onLevel?(0.6)
    await settle()
    #expect(rig.state.micTestLevel == 0.6)
    rig.state.stopMicTest()
    #expect(rig.mic.running && rig.state.standby, "it was listening for the name before")
    rig.state.listensForName = false
    #expect(!rig.mic.running)
    rig.state.startMicTest()
    let sentLater = rig.recordSent()  // opening the microphone set the real one again
    rig.mic.say(20)
    #expect(rig.mic.running)
    rig.state.stopMicTest()
    #expect(!rig.mic.running && rig.state.micTestLevel == nil && sent().isEmpty && sentLater().isEmpty)
}

@MainActor @Test func aMicrophoneTestCanBeHeardUntilItIsForgotten() {
    let rig = Rig("mic-test-sound")
    rig.mic.say(5)
    #expect(rig.state.micTestSound == nil, "listening for the name records nothing")
    rig.state.startMicTest()
    rig.mic.say(5)
    #expect(rig.state.micTestSound == nil, "not before it is stopped")
    rig.state.stopMicTest()
    let first = rig.state.micTestSound
    #expect(first != nil)
    rig.mic.say(5)
    rig.state.stopMicTest()
    #expect(rig.state.micTestSound == first)
    rig.state.startMicTest()
    #expect(rig.state.micTestSound == nil, "a new test replaces it")
    rig.mic.say(5)
    rig.state.forgetMicTest()
    #expect(rig.state.micTestSound == nil && rig.state.micTestLevel == nil)
}
