import AVFoundation
import Foundation
import RafiClient
import RafiCore

/// Voice, from quiet to Live and back:
///
/// A typed request leaves this alone: Live answers it without the microphone.
///
///     standby --name, or a follow-up--> opening --live.state on--> live
///        ^                                                          |
///        +------------ request done, Stop, or an error -------------+
///
/// In standby the microphone reaches only the recogniser on this Mac.
extension AppState {
    static let idleReason = LiveState.finished

    // MARK: - Live

    /// `from`: where the user began to talk, when Live was opened by voice.
    func setLive(_ on: Bool, from: Int? = nil) {
        if on == live { return }
        if !on {
            wantsLive = false
            followUp.close()
            endLive(notify: true)
            return
        }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients()) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            if standby { listen() }
            return
        }
        guard openMicrophone() else {
            overlay.model.showError("Microphone unavailable")
            return
        }
        voiceRouter.hold(from: from ?? voiceRouter.mark)
        session?.stopAllSpeech()  // the user talks now
        live = true
        standby = false
        if let session, status == .connected { startLive(over: session) } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
        showOrb()
    }

    /// Gemma has no voice, and the Mac does not lend it one.
    var voiceNote: String? { engine.keyAccount == nil ? "\(engine.title) answers in writing only." : nil }

    /// Only Qwen Omni knows these names.
    private var chosenVoice: String? { liveVoice && usesQwenLive ? liveVoiceName : nil }

    func startLive(over session: ClientSession) {
        session.startLive(provider: engine.live, autoClose: true, voice: chosenVoice, name: wakeName)
    }

    func liveStateChanged(_ l: LiveState) {
        if live {
            if l.on {
                voiceRouter.goLive()
            } else if l.reason == Self.idleReason, case .opening = voiceRouter.current {
                // A typed request's Live ended just as the voice asked for its own.
            } else {
                endLive(notify: false)
                if l.reason == Self.idleReason { followUp.open(now: audioClock(), window: companion.followUp) }
            }
        } else {
            // Asked no more: stopped while it was connecting. Already on: the brain reconnected.
            typedLive = l.on && (typedLiveAsked || typedLive)
            if l.on { overlay.model.set(state: .idle) }  // it works, it does not listen
        }
        typedLiveAsked = false
        updateListening()
    }

    func liveTranscript(_ t: LiveTranscript) {
        if t.role == "agent" {
            if live || typedLive, t.final == true { showAnswer(t.text) }  // stays after Live has closed
        } else if live, !answerIsProblem {
            answer = nil  // the user goes on: the last answer is read
        }
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        typedLiveAsked = false
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
        if standbyWanted { listen() } else { closeMicrophone() }
    }

    /// Typed text goes to the model that hears the voice, in the same
    /// conversation. The brain keeps what is not for Live (instant commands,
    /// a model that takes no text) for itself.
    ///
    /// A typed request opens Live without the microphone, and nothing is sent
    /// after it is answered: the next text or the name starts again.
    func sendTyped(_ text: String, replay: Bool, over session: ClientSession) {
        if !live { followUp.close() }
        guard !replay, !firstLook, !rehearsing, consent.covers(recipients()) else {
            session.sendText(text, replay: replay)
            return
        }
        typedLiveAsked = !live
        session.sendText(text, live: LiveStart(provider: engine.live, autoClose: true, voice: chosenVoice, name: wakeName))
    }

    /// Esc twice or Stop: nothing starts again without the name.
    func stoppedByUser() {
        followUp.close()
        typedLiveAsked = false
        if live { endLive(notify: true) }
    }

    // MARK: - Standby

    /// Listen for the name on this Mac, asking macOS for permission once.
    func startStandby() {
        guard listensForName, !standbyWanted else { return }
        standbyWanted = true
        authorizeListening { [weak self] problem in
            guard let self, self.standbyWanted else { return }
            self.standbyProblem = problem
            if problem != nil {
                self.standbyWanted = false
            } else if !self.live {
                self.listen()
            }
        }
    }

    func stopStandby() {
        standbyWanted = false
        standbyProblem = nil
        followUp.close()
        guard !live else { return }
        closeMicrophone()
    }

    /// After a new name, language or microphone.
    func restartStandby() {
        guard standbyWanted, !live else { return }
        closeMicrophone()
        listen()
    }

    /// The name is listened for unless Rafi speaks (it would hear itself) or
    /// Live already answers a typed request. A running task does not stop it:
    /// the user calls the name to correct or stop the work.
    var atWork: Bool { typedLive || isSpeaking() }

    func updateListening() { voiceRouter.rest(atWork) }

    private func listen() {
        let language = ListenLocale.pick(setting: voiceLanguage, preferred: Locale.preferredLanguages)
        guard let recognizer = makeRecognizer(language, WakePhrase.forms(of: wakeName)) else {
            return cannotListen("This Mac has no on-device speech recognition for your language.")
        }
        guard openMicrophone() else { return cannotListen("The microphone is unavailable.") }
        voiceRouter.onName = { [weak self] mark in self?.setLive(true, from: mark) }
        voiceRouter.onUtterance = { [weak self] text, mark in self?.heard(text, from: mark) }
        voiceRouter.standBy(recognizer: recognizer, phrase: wakeName)
        standby = true
        updateListening()
    }

    private func cannotListen(_ why: String) {
        standbyWanted = false
        standbyProblem = why
        closeMicrophone()
    }

    /// Something was said without the name. Only for a while after a request
    /// is it worth asking whether it goes on; otherwise it is forgotten here.
    private func heard(_ text: String, from mark: Int) {
        guard standby, followUp.isOpen(now: audioClock()), let session, status == .connected, disclosureAccepted else { return }
        let id = UUID().uuidString
        followUp.ask(id: id, mark: mark)
        session.askTopic(id: id, text: text)
    }

    func topicAnswered(_ t: LiveTopicAnswer) {
        guard standby, let mark = followUp.answer(id: t.id, onTopic: t.on_topic) else { return }
        setLive(true, from: mark)
    }

    /// The command bar's empty field.
    var promptHint: String {
        standby && !live ? "Say “\(wakeName)” or type…" : "Ask Rafi…"
    }

    /// Added to the menu-bar tooltip.
    var standbyText: String { standby ? " Listening for “\(wakeName)”." : "" }

    // MARK: - Microphone

    /// One stream for standby and Live, so nothing is lost between them.
    private func openMicrophone() -> Bool {
        guard !micRunning else { return true }
        voiceRouter.send = { [weak self] chunk in
            guard let self else { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(chunk, seq: self.audioSeq)
        }
        mic.deviceID = chosenMicrophone
        beginAudioCapture()
        do { try mic.start() } catch {
            endAudioCapture()
            return false
        }
        micRunning = true
        return true
    }

    /// Shows the level of the chosen microphone and records it to be played
    /// back; nothing is sent or recognised for it.
    func startMicTest() {
        guard openMicrophone() else { return }
        micTestSound = nil
        micRecording.start()
        micTestLevel = 0
    }

    func stopMicTest() {
        guard micTestLevel != nil else { return }
        endMicTest()
        if !live, !standby { closeMicrophone() }
    }

    /// Stops the test and drops what it recorded.
    func forgetMicTest() {
        stopMicTest()
        micTestSound = nil
    }

    private func endMicTest() {
        guard micTestLevel != nil else { return }
        micTestLevel = nil
        micTestSound = micRecording.finish()
    }

    private func closeMicrophone() {
        standby = false
        endMicTest()
        voiceRouter.off()
        guard micRunning else { return }
        micRunning = false
        mic.stop()
        endAudioCapture()
    }

    /// Microphone, then Speech Recognition. nil = allowed, else what is missing.
    static func askToListen(_ done: @escaping (String?) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { allowed in
            DispatchQueue.main.async {
                guard allowed else { return done("Allow the microphone for Rafi in System Settings.") }
                AppleUtteranceRecognizer.authorize { ok in
                    done(ok ? nil : "Allow Speech Recognition for Rafi in System Settings.")
                }
            }
        }
    }
}
