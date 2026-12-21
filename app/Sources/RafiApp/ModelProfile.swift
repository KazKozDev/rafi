import RafiCore

/// A single user choice may require two different API endpoints.
struct ModelProfile: Equatable {
    let provider: String
    let model: String
    let live: String

    struct Option: Identifiable {
        let title: String
        let profile: ModelProfile
        var id: String { profile.live }
    }

    static let options: [Option] = {
        func pair(_ title: String, _ provider: String, _ live: String, model: String? = nil) -> Option {
            Option(title: title, profile: ModelProfile(provider: provider,
                model: model ?? ModelChoice.preselectedModel(provider: provider), live: live))
        }
        var result = [
            pair("Qwen · Local + Omni Live", "Local", LiveProviders.qwenOmni),
            pair("Gemini Live", "Gemini", LiveProviders.appDefault),
            pair("Gemini Duplex", "Gemini", "gemini-duplex:gemini-live-duplex-1"),
            pair("OpenAI Realtime", "OpenAI", "openai-realtime:gpt-realtime-2.1")
        ]
        for (title, provider, vendor) in [
            ("Qwen 3 VL · Ollama", "Local", "ollama"),
            ("DeepSeek Flash", "DeepSeek", "deepseek"),
            ("DeepSeek V4.1 Flash · Alibaba", "Alibaba DashScope", "dashscope"),
            ("DeepSeek V4.1 Flash · DeepInfra", "DeepInfra", "deepinfra"),
            ("DeepSeek V4.1 Flash · Fireworks", "Fireworks", "fireworks"),
            ("DeepSeek V4.1 Flash · Baseten", "Baseten", "baseten"),
            ("DeepSeek V4.1 Flash · OpenRouter", "OpenRouter", "openrouter")
        ] {
            let model = vendor == "openrouter" ? "deepseek/deepseek-v4.1-flash" : BrainLaunch.provider(named: provider).defaultModel
            result.append(pair(title, provider, "\(vendor)-live:\(model)", model: model))
        }
        return result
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
