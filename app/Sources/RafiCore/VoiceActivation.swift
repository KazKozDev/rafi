import Foundation

/// Pure pieces of "say the name to start": nothing here touches a microphone.

/// The name that opens Live, looked for in what was heard on this Mac.
public enum WakePhrase {
    public static let standard = "Rafi"
    /// How speech recognition writes the standard name.
    static let standardForms = ["rafi", "raffiki", "rafeeki", "rafiky", "рафики", "раффики", "рафикі"]

    /// Lower case, no punctuation or accents, single spaces.
    public static func normalized(_ text: String) -> String {
        text.lowercased().folding(options: [.diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// One alphabet for both sides: a name typed "Operator" is heard as "оператор".
    private static func latin(_ text: String) -> String {
        normalized(text.applyingTransform(.toLatin, reverse: false) ?? text)
    }

    /// What to listen for: the standard name in every spelling, or the user's own phrase.
    public static func forms(of phrase: String) -> [String] {
        let own = normalized(phrase)
        return own.isEmpty || standardForms.contains(own) ? standardForms.map(normalized) : [own]
    }

    /// Whole words only: "графики" never opens Live for "рафики".
    public static func heard(in text: String, phrase: String) -> Bool { place(in: text, phrase: phrase) != nil }

    /// How much of `text` comes before the name, 0...1; nil without the name.
    public static func place(in text: String, phrase: String) -> Double? {
        let words = " " + latin(text) + " "
        let starts = forms(of: phrase).compactMap { words.range(of: " " + latin($0) + " ")?.lowerBound }
        return starts.min().map { Double(words.distance(from: words.startIndex, to: $0)) / Double(words.count) }
    }
}

/// The language to recognise the name in, on this Mac.
public enum ListenLocale {
    /// The voice language from Settings, else the first of the user's
    /// languages that is not English (someone who lists Russian speaks it),
    /// else English.
    public static func pick(setting: String, preferred: [String]) -> String {
        if !setting.isEmpty { return setting }
        let codes = preferred.map { String($0.prefix(while: { $0 != "-" && $0 != "_" })) }
        return codes.first { $0 != "en" } ?? "en"
    }
}

/// Finds where speech begins and ends from loudness alone, so recognition
/// runs only while somebody talks. The threshold follows the room's noise.
public struct SpeechGate: Equatable, Sendable {
    public enum Change: Equatable, Sendable { case none, began, ended }

    static let quietest = 0.004  // RMS over full scale: speech is never softer
    static let aboveNoise = 3.0
    static let beginChunks = 2
    static let endSeconds = 0.8
    static let longestSeconds = 20.0

    let chunkSeconds: Double
    private var floor = 0.002
    private var loud = 0
    private var quiet = 0.0
    private var length = 0.0
    private var softest = 1.0
    public private(set) var speaking = false

    public init(chunkSeconds: Double = 0.04) { self.chunkSeconds = chunkSeconds }

    public mutating func push(rms: Double) -> Change {
        let isLoud = rms > max(Self.quietest, floor * Self.aboveNoise)
        if !speaking {
            // Follow the room: down at once, up slowly.
            floor = rms < floor ? rms : floor + (rms - floor) * 0.02
            loud = isLoud ? loud + 1 : 0
            guard loud >= Self.beginChunks else { return .none }
            speaking = true
            (loud, quiet, length, softest) = (0, 0, 0, 1)
            return .began
        }
        length += chunkSeconds
        softest = min(softest, rms)
        quiet = isLoud ? 0 : quiet + chunkSeconds
        if length >= Self.longestSeconds { floor = max(floor, softest) }  // steady noise, not a voice
        guard quiet >= Self.endSeconds || length >= Self.longestSeconds else { return .none }
        speaking = false
        return .ended
    }
}

/// The last seconds of sound, kept in memory only, so the words said while
/// Live is still connecting are not lost.
public struct HeldAudio: Sendable {
    public static let seconds = 15.0
    let capacity: Int
    private var chunks: [Data] = []
    /// Number of the next chunk; marks taken from it stay valid as old chunks drop.
    public private(set) var next = 0

    public init(chunkSeconds: Double = 0.04, seconds: Double = Self.seconds) {
        capacity = max(1, Int((seconds / chunkSeconds).rounded()))
    }

    public mutating func add(_ chunk: Data) {
        chunks.append(chunk)
        next += 1
        if chunks.count > capacity { chunks.removeFirst(chunks.count - capacity) }
    }

    public func since(_ mark: Int) -> [Data] { Array(chunks.suffix(max(0, next - mark))) }

    public mutating func clear() { chunks.removeAll() }
}

/// After a finished request the user can go on without the name for a while.
public struct FollowUp: Equatable, Sendable {
    public static let standardWindow: TimeInterval = 120
    private var until: TimeInterval?
    private var asked: (id: String, mark: Int)?

    public init() {}

    public static func == (a: FollowUp, b: FollowUp) -> Bool {
        a.until == b.until && a.asked?.id == b.asked?.id && a.asked?.mark == b.asked?.mark
    }

    /// `window`: how long; nil = the name is always needed.
    public mutating func open(now: TimeInterval, window: TimeInterval? = standardWindow) { until = window.map { now + $0 } }
    public mutating func close() { (until, asked) = (nil, nil) }
    public func isOpen(now: TimeInterval) -> Bool { until.map { now < $0 } ?? false }

    /// Something was heard: ask about it. Only the newest question counts.
    public mutating func ask(id: String, mark: Int) { asked = (id, mark) }

    /// Where the audio of the follow-up begins; nil when the answer is no,
    /// came for an older question, or the window was closed meanwhile.
    public mutating func answer(id: String, onTopic: Bool) -> Int? {
        guard let question = asked, question.id == id, until != nil else { return nil }
        asked = nil
        return onTopic ? question.mark : nil
    }
}
