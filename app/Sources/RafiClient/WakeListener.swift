import AVFoundation
import Foundation
import RafiCore
import Speech

/// Turns one utterance at a time into text on this Mac.
public protocol UtteranceRecognizing: AnyObject {
    /// (utterance, text so far, final). Any thread.
    var onText: ((Int, String, Bool) -> Void)? { get set }
    func begin(_ utterance: Int)
    func append(_ pcm: Data)
    func end()
    func cancel()
}

/// Apple's recogniser, with the network path switched off: when the language
/// has no on-device model there is no recogniser at all, never a server.
public final class AppleUtteranceRecognizer: UtteranceRecognizing {
    public var onText: ((Int, String, Bool) -> Void)?
    private let recognizer: SFSpeechRecognizer
    private let hints: [String]
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    public init?(language: String, hints: [String]) {
        guard let r = SFSpeechRecognizer(locale: Self.locale(language)), r.supportsOnDeviceRecognition else { return nil }
        recognizer = r
        self.hints = hints
    }

    /// "ru" -> ru-RU: the recogniser lists full locales only.
    static func locale(_ language: String) -> Locale {
        let all = SFSpeechRecognizer.supportedLocales()
        let own = Locale(identifier: language)
        let likely = Locale(identifier: own.language.maximalIdentifier)
        let code = own.language.languageCode
        return all.first { $0.language.languageCode == code && $0.region == likely.language.region.map { Locale.Region($0.identifier) } }
            ?? all.first { $0.language.languageCode == code } ?? own
    }

    public static func authorize(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { done(status == .authorized) }
        }
    }

    public func begin(_ utterance: Int) {
        cancel()
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = true
        r.taskHint = .dictation
        r.contextualStrings = hints
        request = r
        var last = ""
        task = recognizer.recognitionTask(with: r) { [weak self] result, error in
            if let result { last = result.bestTranscription.formattedString }
            // An error ends the utterance ("no speech"): what was heard so far stands.
            let final = error != nil || result?.isFinal == true
            self?.onText?(utterance, last, final)
        }
    }

    public func append(_ pcm: Data) {
        let n = pcm.count / 2
        guard let request, n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let out = buf.floatChannelData?[0] else { return }
        buf.frameLength = AVAudioFrameCount(n)
        for (i, s) in PCMSamples.int16(pcm).enumerated() { out[i] = Float(s) / 32768 }
        request.append(buf)
    }

    public func end() { request?.endAudio() }

    public func cancel() {
        task?.cancel()
        (task, request) = (nil, nil)
    }
}

enum PCMSamples {
    static func int16(_ pcm: Data) -> [Int16] {
        let b = [UInt8](pcm)
        return stride(from: 0, to: b.count - 1, by: 2).map { Int16(bitPattern: UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8) }
    }
}

/// Where the microphone goes. Exactly one place at a time, decided under a
/// lock, because chunks arrive on the audio thread:
///  - `standby`: the recogniser on this Mac; nothing leaves it.
///  - `opening`: held in memory until Live answers.
///  - `live`: the Live model.
public final class VoiceRouter {
    public enum Mode: Equatable, Sendable { case off, standby, opening(from: Int), live }

    /// Sound kept from before the recogniser noticed speech or the name.
    static let leadChunks = 12  // ~0.5 s
    static let nameChunks = 50  // ~2 s: the name itself plus recognition delay
    /// ~0.5 s: the room after Rafi's own voice.
    static let restTail = 12
    static let placeMargin = 25  // ~1 s: the name's place is an estimate

    /// The name was heard; the mark is where to start the audio for Live.
    public var onName: ((Int) -> Void)?
    /// A whole utterance without the name, and where it begins.
    public var onUtterance: ((String, Int) -> Void)?
    /// Audio for the Live model, in order.
    public var send: ((Data) -> Void)?

    private let lock = NSRecursiveLock()
    private var mode: Mode = .off
    private var gate = SpeechGate()
    private var held = HeldAudio()
    private var recognizer: UtteranceRecognizing?
    private var phrase = WakePhrase.standard
    private var utterance = 0
    private var utteranceMark = 0
    private var resting = false
    private var skip = 0

    public init() {}

    public var current: Mode { lock.withLock { mode } }
    /// "Now", for audio that should start with the next chunk.
    public var mark: Int { lock.withLock { held.next } }

    /// Listen for `phrase` on this Mac.
    public func standBy(recognizer: UtteranceRecognizing, phrase: String) {
        lock.withLock {
            self.recognizer?.cancel()
            self.recognizer = recognizer
            self.phrase = phrase
            recognizer.onText = { [weak self] id, text, final in self?.recognized(id, text, final) }
            (gate, mode) = (SpeechGate(), .standby)
            held.clear()
        }
    }

    /// While Rafi works or speaks nobody listens for the name: standby
    /// drops the sound, and what was half heard is forgotten.
    public func rest(_ on: Bool) {
        lock.withLock {
            guard on != resting else { return }
            (resting, skip) = (on, on ? 0 : Self.restTail)
            guard mode == .standby else { return }
            recognizer?.cancel()
            utterance += 1  // a late result is about the old one
            gate = SpeechGate()
            held.clear()
        }
    }

    /// Live was asked for: hold everything from `from` on until it answers.
    public func hold(from: Int) {
        lock.withLock {
            recognizer?.cancel()
            mode = .opening(from: from)
        }
    }

    /// Live answered: what was held first, then every new chunk.
    public func goLive() {
        lock.withLock {
            if case .opening(let from) = mode { held.since(from).forEach { send?($0) } }
            recognizer?.cancel()
            held.clear()
            mode = .live
        }
    }

    public func off() {
        lock.withLock {
            recognizer?.cancel()
            (recognizer, mode) = (nil, .off)
            held.clear()
        }
    }

    public func handle(_ chunk: Data) {
        lock.withLock {
            switch mode {
            case .off: return
            case .live: send?(chunk)
            case .opening: held.add(chunk)
            case .standby: listen(chunk)
            }
        }
    }

    private func listen(_ chunk: Data) {
        guard !resting else { return }
        guard skip == 0 else { return skip -= 1 }
        held.add(chunk)
        switch gate.push(rms: AudioLevel.rms(PCMSamples.int16(chunk))) {
        case .began:
            utterance += 1
            utteranceMark = max(0, held.next - Self.leadChunks)
            recognizer?.begin(utterance)
            held.since(utteranceMark).forEach { recognizer?.append($0) }
        case .ended:
            recognizer?.append(chunk)
            recognizer?.end()
        case .none:
            if gate.speaking { recognizer?.append(chunk) }
        }
    }

    /// Where the name was said. A recogniser may notice it only at the end of
    /// the sentence, long after; what was said before it is not for Live.
    private func nameMark(_ place: Double) -> Int {
        let estimate = utteranceMark + Int(place * Double(held.next - utteranceMark)) - Self.placeMargin
        return max(utteranceMark, min(estimate, held.next - Self.nameChunks))
    }

    private func recognized(_ id: Int, _ text: String, _ final: Bool) {
        lock.withLock {
            guard mode == .standby, id == utterance, !text.isEmpty else { return }
            if let place = WakePhrase.place(in: text, phrase: phrase) {
                let from = nameMark(place)
                hold(from: from)  // at once, so one name opens Live once
                DispatchQueue.main.async { [weak self] in self?.onName?(from) }
            } else if final {
                let from = utteranceMark
                utterance += 1  // answered: a late result says nothing new
                DispatchQueue.main.async { [weak self] in self?.onUtterance?(text, from) }
            }
        }
    }
}
