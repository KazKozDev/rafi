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
    }
}

@Test func onlyQwenIsOffered() {
    #expect(ModelProfile.options.map(\.title) == ["Qwen Omni", "Qwen · Local + Omni Live"])
    #expect(ModelProfile.options.first?.profile.live == LiveProviders.appDefault)
    #expect(BrainLaunch.offered.compactMap(\.keyAccount) == ["DASHSCOPE_API_KEY"])
}

@Test func settingsHasNoSeparateKeysTab() {
    #expect(SettingsView.Pane.allCases.map(\.rawValue) == ["Models", "Voice", "Controls", "System"])
}

@MainActor @Test func modelProfileSwitchNeverStartsAudio() throws {
    let state = onboardingState()
    let qwen = try #require(ModelProfile.options.first)
    let local = try #require(ModelProfile.options.last)
    state.applyProfile(qwen.profile)
    #expect(state.modelProfile == qwen.profile)
    #expect(!state.qwenAudio)
    state.applyProfile(local.profile)
    #expect(state.modelProfile == local.profile)
    #expect(!state.qwenAudio)
}
