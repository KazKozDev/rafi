import RafiCore

/// A single user choice may require two different API endpoints.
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

    /// The first entry is the default Live model (`LiveProviders.appDefault`).
    static let options: [Option] = [
        pair("Qwen Omni", "Alibaba DashScope", LiveProviders.qwenOmni),
        pair("Qwen · Local + Omni Live", "Local", LiveProviders.qwenOmni),
    ]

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
