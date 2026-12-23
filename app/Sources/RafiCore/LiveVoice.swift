/// The voices offered for spoken replies: Qwen Omni's, each tried in Russian.
public struct LiveVoice: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case female = "Female", male = "Male" }
    /// The name the model knows it by.
    public let id: String
    public let kind: Kind
    public let note: String
    public var title: String { "\(id), \(note)" }

    public static let standard = "Tina"
    public static let all = [
        LiveVoice(id: "Tina", kind: .female, note: "warm"),
        LiveVoice(id: "Serena", kind: .female, note: "gentle"),
        LiveVoice(id: "Katerina", kind: .female, note: "mature"),
        LiveVoice(id: "Andre", kind: .male, note: "deep and steady"),
        LiveVoice(id: "Alek", kind: .male, note: "reserved"),
        LiveVoice(id: "Aiden", kind: .male, note: "young"),
    ]

    /// A saved name, or the standard one when it is not offered (any more).
    public static func known(_ name: String?) -> String { all.first { $0.id == name }?.id ?? standard }
}
