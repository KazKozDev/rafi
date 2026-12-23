import Testing
@testable import RafiCore

/// A provider with no key says so and offers a model that works.
@Suite struct ModelChoiceTests {
    let noKeys: (String) -> Bool = { _ in false }

    @Test func demoIsNotOfferedAsAModel() {
        #expect(!BrainLaunch.providers.contains { $0.scripted || $0.name == "Demo" })
    }

    @Test func chatGPTPlanIsOfferedOnlyWithAChatGPTSignIn() {
        for state in [ChatGPTPlan.SignIn.unchecked, .missing, .apiKey, .signedOut, .unknown] {
            let offer = ModelChoice.offer(provider: "OpenAI", chatgpt: state, keySaved: noKeys)
            #expect(offer != nil && offer?.provider == nil, "\(state)")
            #expect(offer?.title == "Pick a real model", "\(state)")
        }
    }

    @Test func aSavedKeyOffersThatProvider() {
        let offer = ModelChoice.offer(provider: "OpenAI", chatgpt: .missing, keySaved: { $0 == "GEMINI_API_KEY" })
        #expect(offer?.provider == "Gemini")
        #expect(offer?.title == "Use Gemini")
    }

    @Test func missingKeyWithCodexSignedInOffersTheChatGPTPlan() {
        let offer = ModelChoice.offer(provider: "OpenAI", chatgpt: .chatgpt, keySaved: noKeys)
        #expect(offer?.provider == ChatGPTPlan.providerName)
        #expect(offer?.note.contains("OpenAI needs a key") == true)
    }

    @Test func missingKeyWithoutCodexPointsAtSettings() {
        let offer = ModelChoice.offer(provider: "OpenAI", chatgpt: .signedOut, keySaved: noKeys)
        #expect(offer != nil)
        #expect(offer?.provider == nil)
        #expect(offer?.note.contains("Settings > Intelligence") == true)
    }

    @Test func aWorkingModelGetsNoOffer() {
        #expect(ModelChoice.offer(provider: "OpenAI", chatgpt: .chatgpt, keySaved: { $0 == "OPENAI_API_KEY" }) == nil)
        #expect(ModelChoice.offer(provider: ChatGPTPlan.providerName, chatgpt: .chatgpt, keySaved: noKeys) == nil)
        #expect(ModelChoice.offer(provider: "Local", chatgpt: .missing, keySaved: noKeys) == nil)
    }

    @Test func savingAKeyReplacesOnlyTheAppsOwnPick() {
        func after(_ current: String, _ account: String, picked: Bool = true, saved: String = "") -> String? {
            ModelChoice.providerAfterSavingKey(current: current, account: account, pickedForMe: picked, keySaved: { $0 == saved })
        }
        #expect(after("OpenAI", "ANTHROPIC_API_KEY") == "Anthropic")
        #expect(after("OpenAI", "ANTHROPIC_API_KEY", picked: false) == nil)
        #expect(after("OpenAI", "ANTHROPIC_API_KEY", saved: "OPENAI_API_KEY") == nil, "a working pick stays")
        #expect(after("OpenAI", "NOT_A_KEY") == nil)
    }

    @Test func turningTheChatGPTPlanOffNeverGoesBackToDemo() {
        #expect(ModelChoice.providerAfterChatGPTOff(previous: "Demo") == ModelChoice.defaultProvider)
        #expect(ModelChoice.providerAfterChatGPTOff(previous: nil) == ModelChoice.defaultProvider)
        #expect(ModelChoice.providerAfterChatGPTOff(previous: ChatGPTPlan.providerName) == ModelChoice.defaultProvider)
        #expect(ModelChoice.providerAfterChatGPTOff(previous: "Anthropic") == "Anthropic")
        #expect(ModelChoice.providerAfterChatGPTOff(previous: "gone") == ModelChoice.defaultProvider)
    }
}
