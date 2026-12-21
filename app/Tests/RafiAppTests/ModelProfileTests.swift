import RafiCore
import Testing
@testable import RafiApp

@Test func modelProfilesUseSupportedEndpoints() {
    #expect(Set(ModelProfile.options.map(\.id)).count == ModelProfile.options.count)
    for option in ModelProfile.options {
        let p = option.profile
        #expect(p.title == option.title)
        #expect(BrainLaunch.providers.contains { $0.name == p.provider })
        #expect(LiveProviders.forApp(p.live) == p.live)
        #expect(!p.model.isEmpty)
        if LiveProviders.usesLocalSTT(p.live) { #expect(p.live.hasSuffix(":" + p.model)) }
    }
}

@MainActor @Test func modelProfileSwitchKeepsAudioOptIn() throws {
    let state = onboardingState()
    let qwen = try #require(ModelProfile.options.first { $0.id == LiveProviders.qwenOmni })
    let duplex = try #require(ModelProfile.options.first { $0.id.hasPrefix("gemini-duplex:") })
    state.applyProfile(qwen.profile)
    #expect(state.modelProfile == qwen.profile)
    #expect(!state.allowQwenAudio)
    state.allowQwenAudio = true
    state.applyProfile(duplex.profile)
    #expect(state.modelProfile == duplex.profile)
    #expect(!state.allowQwenAudio)
}
