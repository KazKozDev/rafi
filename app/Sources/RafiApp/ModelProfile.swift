import RafiCore

/// A single user choice may require two different API endpoints.
///
/// Two lists, one catalog: `primaryOptions` is the short everyday choice
/// (the menu bar and the top of Settings > Models); `advancedOptions` keeps
/// every other supported endpoint one step deeper. `options` is both, for
/// title lookups and anything that needs the full catalog.
struct ModelProfile: Equatable, Hashable {
    let provider: String
    let model: String
    let live: String

    struct Option: Identifiable {
        let title: String
        let profile: ModelProfile
        /// Provider + model + live: two profiles may share one Live endpoint
        /// (Qwen Omni on Alibaba DashScope and on this Mac via Ollama).
        var id: String { "\(profile.provider)|\(profile.model)|\(profile.live)" }
    }

    private static func pair(_ title: String, _ provider: String, _ live: String, model: String? = nil) -> Option {
        Option(title: title, profile: ModelProfile(provider: provider,
            model: model ?? ModelChoice.preselectedModel(provider: provider), live: live))
    }

    /// OpenAI-compatible Live for one vendor: the local STT pipeline with
    /// this vendor's chat model behind it.
    private static func compatPair(_ title: String, _ provider: String, _ vendor: String, model: String? = nil) -> Option {
        let m = model ?? ModelChoice.preselectedModel(provider: provider)
        return pair(title, provider, "\(vendor)-live:\(m)", model: m)
    }

    /// The short everyday list. The first entry is the default Live model
    /// (`LiveProviders.appDefault`): native full-duplex, voice straight to
    /// the model. The Demo model is deliberately not a profile: a profile
    /// needs a real Live endpoint, and Demo stays one picker step away
    /// under "Choose separately".
    static let primaryOptions: [Option] = [
        pair("Gemini Duplex", "Gemini", "gemini-duplex:gemini-live-duplex-1"),
        pair("Qwen Omni", "Alibaba DashScope", LiveProviders.qwenOmni),
        pair("Qwen · Local + Omni Live", "Local", LiveProviders.qwenOmni),
        compatPair("DeepSeek Flash · Local Voice", "DeepSeek", "deepseek"),
    ]

    /// Every other supported endpoint, one step deeper.
    static let advancedOptions: [Option] = [
        pair("Gemini Live", "Gemini", "gemini-live:gemini-live-1"),
        pair("OpenAI Realtime", "OpenAI", "openai-realtime:gpt-realtime-2.1"),
        compatPair("DeepSeek V4.1 Flash · Alibaba", "Alibaba DashScope", "dashscope"),
        compatPair("DeepSeek V4.1 Flash · DeepInfra", "DeepInfra", "deepinfra"),
        compatPair("DeepSeek V4.1 Flash · Fireworks", "Fireworks", "fireworks"),
        compatPair("DeepSeek V4.1 Flash · Baseten", "Baseten", "baseten"),
        compatPair("DeepSeek V4.1 Flash · OpenRouter", "OpenRouter", "openrouter",
                   model: "deepseek/deepseek-v4.1-flash"),
    ]

    static let options: [Option] = primaryOptions + advancedOptions

    /// Live endpoints for the separate picker, one entry per endpoint (the
    /// first profile that uses it names it).
    static let liveChoices: [(title: String, live: String)] = {
        var seen = Set<String>()
        return options.compactMap { option in
            seen.insert(option.profile.live).inserted
                ? (title: option.profile.liveTitle, live: option.profile.live) : nil
        }
    }()

    var title: String {
        Self.options.first { $0.profile == self }?.title ?? "\(provider) + \(liveTitle)"
    }

    var liveTitle: String {
        if live == LiveProviders.qwenOmni { return "Qwen Omni" }
        return Self.options.first { $0.profile.live == live }?.title ?? "Custom Live"
    }
}

extension AppState {
    var modelProfile: ModelProfile { ModelProfile(provider: provider, model: model, live: liveProvider) }

    func applyProfile(_ profile: ModelProfile) {
        guard profile != modelProfile else { return }
        if provider != profile.provider || model != profile.model {
            provider = profile.provider
            model = profile.model
        }
        if liveProvider != profile.live { liveProvider = profile.live }
        brainSettingsChanged()
    }
}
