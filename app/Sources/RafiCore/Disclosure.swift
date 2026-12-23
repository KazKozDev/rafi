import Foundation

/// What Rafi tells people about the data it sends, and to whom. Pure, so
/// the wording is tested and the same in onboarding, the popover and the
/// menu bar.
public enum Disclosure {
    /// The company that receives data for a brain vendor prefix; nil when
    /// nothing leaves the Mac (a local model).
    public static func company(vendor: String) -> String? {
        switch vendor.lowercased() {
        case "gemini", "google", "gemini-live", "gemini-computer-use", "gemini-decision": return "Google"
        case "dashscope", "qwen", "qwen-omni": return "Alibaba Cloud"
        case "jev", "typesafe": return "TypeSafe"  // the Jev safety check
        default: return nil
        }
    }

    /// Brain specs that send nothing anywhere: the offline safety checks, the
    /// scripted fakes and anything turned off.
    private static let offlineSpecs: Set<String> = [
        "local", "heuristic", "none", "fake", "off",
    ]
    /// Servers the user runs: named only when their address is not loopback.
    private static let selfHosted: [String: String] = [
        "ollama": "Ollama", "nemotron": "Nemotron",
    ]

    /// Who a brain spec sends data to (`session.created.provider` or
    /// `decider`): "Google", "the Ollama server at gpu-box.lan". nil when it runs on this Mac (an offline check, a
    /// server at a loopback address). A vendor this
    /// list does not know is named by its own id, never left out.
    /// `baseURL`: a self-hosted vendor's address as the brain reads it.
    public static func recipient(spec: String?, baseURL: (String) -> String? = { _ in nil }) -> String? {
        guard let raw = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let vendor = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        if offlineSpecs.contains(vendor) { return nil }
        if vendor == "structured" { return recipient(spec: rest, baseURL: baseURL) }  // structured:<provider spec>
        if let label = selfHosted[vendor] { return remoteServer(baseURL: baseURL(vendor), label: label) }
        return company(vendor: vendor) ?? vendor
    }

    /// Who receives data while Rafi runs: the engine's company.
    /// `localBaseURL`: where Ollama runs. Only a loopback address keeps
    /// frames on this Mac; any other host is named.
    /// `decider`: the brain's safety checker spec (`gemini-decision:...`),
    /// named by its company (`deciderCompany`).
    /// `brainSpecs`: the planner and safety check the
    /// connected brain reported (`session.created`), named with `recipient`.
    /// A brain the app did not start can use other companies than the app's
    /// settings say (a key in the shell it was started from).
    public static func recipients(provider: String, localBaseURL: String? = nil, decider: String? = nil,
                                  brainSpecs: [String] = [], baseURL: (String) -> String? = { _ in nil }) -> [String] {
        let engine = notesRecipient(provider: provider, localBaseURL: localBaseURL)
        let named = [engine, deciderCompany(decider)] + brainSpecs.map { recipient(spec: $0, baseURL: baseURL) }
        return named.compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// A self-hosted server off this Mac ("the Ollama server at gpu-box.lan");
    /// nil for no address (the brain's default, on this Mac) or a loopback one.
    static func remoteServer(baseURL: String?, label: String) -> String? {
        guard let raw = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let host = URL(string: raw)?.host, !host.isEmpty else { return "the \(label) server at \(raw)" }
        return isLoopback(host: host) ? nil : "the \(label) server at \(host)"
    }

    /// The company a decider (the safety check, `decider` in the brain's
    /// config) sends the proposed action, the task and the newest frame to.
    /// nil for the offline and self-hosted checkers.
    /// `structured:<provider>` is named by that provider's company.
    public static func deciderCompany(_ spec: String?) -> String? {
        guard let spec = spec?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty else { return nil }
        let parts = spec.split(separator: ":").map(String.init)
        return company(vendor: parts[0].lowercased() == "structured" && parts.count > 1 ? parts[1] : parts[0])
    }

    /// The decider the brain the app starts will use: RAFI_DECIDER,
    /// else the top-level `decider` in the brain's config file. nil when
    /// neither is set (the brain's default, the offline check).
    public static func deciderSpec(env: [String: String], configText: String?) -> String? {
        if let v = env["RAFI_DECIDER"], !v.isEmpty { return v }
        return configValue(section: "", key: "decider", configText: configText)
    }

    /// One `key = "value"` of the brain's TOML config, in `section` ("" is the
    /// top level); a dotted `section.key` at the top level counts too.
    static func configValue(section wanted: String, key wantedKey: String, configText: String?) -> String? {
        guard let text = configText else { return nil }
        var section = ""
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") { section = t.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")); continue }
            guard let eq = t.firstIndex(of: "=") else { continue }
            let key = t[..<eq].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\"", with: "")
            let value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let dotted = wanted.isEmpty ? wantedKey : "\(wanted).\(wantedKey)"
            if (section == wanted && key == wantedKey) || (section.isEmpty && key == dotted) {
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    /// True for localhost and loopback addresses (127.0.0.0/8, ::1), the same
    /// rule the brain uses; any other name may resolve off this Mac.
    public static func isLoopback(host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" || h == "0:0:0:0:0:0:0:1" { return true }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    /// The Local model's server when it is not on this Mac ("the Ollama
    /// server at gpu-box.lan"); nil for the default or a loopback address.
    public static func localServer(baseURL: String?) -> String? {
        remoteServer(baseURL: baseURL, label: "Ollama")
    }

    /// The Ollama base URL the brain the app starts will use: the
    /// RAFI_OLLAMA_BASE_URL variable, else `ollama` under
    /// `[base_urls]` (or `base_urls.ollama`) in the brain's config file.
    public static func ollamaBaseURL(env: [String: String], configText: String?) -> String? {
        baseURL(vendor: "ollama", env: env, configText: configText)
    }

    /// A vendor's base URL as the brain the app starts will read it
    /// (`Config.base_url_unchecked`): RAFI_<VENDOR>_BASE_URL, else
    /// `<vendor>` under `[base_urls]` (or `base_urls.<vendor>`) in the config
    /// file. nil when neither is set (the brain's default).
    public static func baseURL(vendor: String, env: [String: String], configText: String?) -> String? {
        let name = "RAFI_\(vendor.uppercased().replacingOccurrences(of: "-", with: "_"))_BASE_URL"
        if let v = env[name], !v.isEmpty { return v }
        return configValue(section: "base_urls", key: vendor, configText: configText)
    }

    /// "Google", "Google and TypeSafe", "Alibaba Cloud, Google and TypeSafe".
    public static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// The first-run screen, shown once before any frame is sent. With
    /// `voiceLocal`, speech becomes text on this Mac and the voice is not sent.
    /// With memory on (the default) it also says what memory sends.
    public static func firstRun(recipients: [String], voiceLocal: Bool = false, memoryOn: Bool = false) -> String {
        guard !recipients.isEmpty else {
            let base = "Rafi reads your screen, your voice and the text of the app you are using on this Mac only, while it is running."
            return memoryOn ? base + " " + memoryLocal : base
        }
        let base = voiceLocal
            ? "Rafi sends your screen and the text of the app you are using to \(list(recipients)), while it is running. Your voice stays on this Mac."
            : "Rafi sends your screen, your voice and the text of the app you are using to \(list(recipients)), while it is running."
        return memoryOn ? base + " " + memorySent : base
    }

    static let voiceStays = "; your voice stays on this Mac"

    /// Who receives per-app notes: the planner only (they go into its prompt),
    /// named as in `recipients`; for the Local model, its server when that is
    /// not on this Mac. nil: they stay on this Mac.
    public static func notesRecipient(provider: String, localBaseURL: String?) -> String? {
        let vendor = BrainLaunch.provider(named: provider).vendor
        return vendor == "ollama" ? localServer(baseURL: localBaseURL) : company(vendor: vendor)
    }

    /// Per-app notes (Settings > Privacy), in "What leaves your Mac" and the notes section.
    public static func appNotesLine(recipient: String?) -> String {
        guard let recipient else {
            return "Notes for one app stay on this Mac: the model you picked runs here."
        }
        return "Notes for one app go to \(recipient) with requests while that app is the one Rafi works in or the one in front."
    }

    /// Memory (Settings > Privacy), when the model is remote.
    public static let memorySent = "Memory is on: your requests also carry a short list of your recent tasks and stated preferences, kept only on this Mac in ~/.rafi."
    /// Memory with a model on this Mac: nothing leaves it.
    public static let memoryLocal = "Memory is on: your recent tasks and stated preferences stay on this Mac in ~/.rafi."

    /// What the user agreed to: the set of companies named in the disclosure
    /// they accepted (nil before the first acceptance). Turning Live on or
    /// switching the model can add a company; nothing goes to it until the
    /// user accepts a disclosure that names it.
    public struct Consent: Equatable, Sendable {
        public private(set) var accepted: Set<String>?

        public init(accepted: Set<String>? = nil) { self.accepted = accepted }

        /// Companies in `recipients` not accepted yet (all of them before the
        /// first acceptance), in the order given.
        public func unaccepted(_ recipients: [String]) -> [String] {
            recipients.filter { !(accepted ?? []).contains($0) }
        }

        /// True when the disclosure was accepted once and covers everyone in
        /// `recipients`. An empty list (everything stays on this Mac) still
        /// needs the first acceptance.
        public func covers(_ recipients: [String]) -> Bool {
            accepted != nil && unaccepted(recipients).isEmpty
        }

        /// "I understand": the accepted set grows to include `recipients`.
        public mutating func accept(_ recipients: [String]) {
            accepted = (accepted ?? []).union(recipients)
        }

        /// The stored form (sorted names), nil before the first acceptance.
        public var stored: [String]? { accepted.map { $0.sorted() } }

        /// From UserDefaults. `legacyAccepted` is the old plain flag: an
        /// install that accepted before the set existed agreed to what that
        /// screen named, `legacyRecipients`.
        public static func load(stored: [String]?, legacyAccepted: Bool, legacyRecipients: () -> [String]) -> Consent {
            if let stored { return Consent(accepted: Set(stored)) }
            return legacyAccepted ? Consent(accepted: Set(legacyRecipients())) : Consent()
        }
    }

    /// The extra line when the disclosure is shown again: who is new.
    public static func newRecipientsLine(_ new: [String]) -> String? {
        new.isEmpty ? nil : "New since you last agreed: \(list(new))."
    }

    /// The menu-bar line. While Rafi works on something (a task, push to
    /// talk, Live): "Screen → Google". While idle frames stay with
    /// the brain on this Mac until you ask: "Shared with Google when you ask".
    public static func menuBarTitle(recipients: [String], active: Bool = true) -> String {
        if recipients.isEmpty { return "Stays on this Mac" }
        guard active else { return "Shared with \(list(recipients)) when you ask" }
        return "Screen → \(recipients.joined(separator: ", "))"
    }

    /// The indicator sentence (tooltip, popover, Settings): what is sent, and
    /// to whom; while idle, that it is shared only when you ask.
    public static func indicator(recipients: [String], active: Bool = true, voiceLocal: Bool = false) -> String {
        if recipients.isEmpty { return "Your screen, voice and app text stay on this Mac" }
        let what = voiceLocal ? "your screen and app text" : "your screen, voice and app text"
        let stays = voiceLocal ? voiceStays : ""
        return active ? "Sending \(what) to \(list(recipients))\(stays)"
            : "Shared with \(list(recipients)) when you ask: \(what)\(stays)"
    }
}
