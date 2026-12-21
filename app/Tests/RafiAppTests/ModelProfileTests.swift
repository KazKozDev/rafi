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

@Test func primaryProfilesAreTheShortEverydayList() {
    #expect(ModelProfile.primaryOptions.map(\.title) == [
        "Gemini Duplex", "Qwen Omni", "Qwen · Local + Omni Live", "DeepSeek Flash · Local Voice",
    ])
    // The first primary profile is the default Live model, so a fresh
    // install shows one named profile, not a composite of two choices.
    #expect(ModelProfile.primaryOptions.first?.profile.live == LiveProviders.appDefault)
    // Advanced keeps every other supported endpoint.
    let advancedLives = ModelProfile.advancedOptions.map(\.profile.live)
    #expect(advancedLives.contains("gemini-live:gemini-live-1"))
    #expect(advancedLives.contains("openai-realtime:gpt-realtime-2.1"))
    #expect(ModelProfile.options.count == ModelProfile.primaryOptions.count + ModelProfile.advancedOptions.count)
    // The separate picker's Live list has one entry per endpoint.
    #expect(Set(ModelProfile.liveChoices.map(\.live)).count == ModelProfile.liveChoices.count)
}

@MainActor @Test func modelProfileSwitchNeverStartsAudio() throws {
    let state = onboardingState()
    let qwen = try #require(ModelProfile.options.first { $0.profile.live == LiveProviders.qwenOmni })
    let duplex = try #require(ModelProfile.options.first { $0.profile.live.hasPrefix("gemini-duplex:") })
    state.applyProfile(qwen.profile)
    #expect(state.modelProfile == qwen.profile)
    #expect(!state.qwenAudio)
    state.applyProfile(duplex.profile)
    #expect(state.modelProfile == duplex.profile)
    #expect(!state.qwenAudio)
}
