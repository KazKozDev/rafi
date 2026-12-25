import Testing
@testable import RafiCore

@Suite struct ModelChoiceTests {
    @Test func demoIsNotOfferedAsAModel() {
        #expect(!BrainLaunch.providers.contains { $0.scripted || $0.name == "Demo" })
    }

    @Test func aFreshInstallStartsOnTheEngineWithASavedKeyElseOnQwen() {
        #expect(ModelChoice.defaultProvider == "Alibaba DashScope")
        #expect(ModelChoice.firstWorking { _ in false } == "Alibaba DashScope")
        #expect(ModelChoice.firstWorking { $0 == "GEMINI_API_KEY" } == "Gemini")
        #expect(ModelChoice.firstWorking { _ in true } == "Alibaba DashScope")
        #expect(ModelChoice.firstWorking { $0 == "OPENAI_API_KEY" } == "Alibaba DashScope", "a removed provider's key")
    }

    @Test func savingAKeyReplacesOnlyTheAppsOwnPick() {
        func after(_ current: String, _ account: String, picked: Bool = true, saved: String = "") -> String? {
            ModelChoice.providerAfterSavingKey(current: current, account: account, pickedForMe: picked, keySaved: { $0 == saved })
        }
        #expect(after("Alibaba DashScope", "GEMINI_API_KEY") == "Gemini")
        #expect(after("Alibaba DashScope", "GEMINI_API_KEY", picked: false) == nil)
        #expect(after("Alibaba DashScope", "GEMINI_API_KEY", saved: "DASHSCOPE_API_KEY") == nil, "a working pick stays")
        #expect(after("Alibaba DashScope", "NOT_A_KEY") == nil)
        #expect(after("Local", "GEMINI_API_KEY") == nil, "Gemma needs no key")
    }
}
