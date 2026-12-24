import Foundation
import RafiClient
import RafiCore
import Testing
@testable import RafiApp

@MainActor
private func freshState(suite: String = "ai.rafi.app.first-model-tests") -> (AppState, UserDefaults) {
    KeychainStore.service = "ai.rafi.first-model-tests"  // never the real keys
    AppState.keyPresence.clear()
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.applyBrainSettings = {}
    return (s, store)
}

/// Nothing chosen and no key on this Mac: the default engine, marked as picked
/// for the user so a key saved later can replace it.
@MainActor @Test func aNewUserWithNothingSetUpStartsOnTheDefaultProvider() {
    let (s, store) = freshState()
    #expect(s.provider == ModelChoice.defaultProvider)
    #expect(s.missingKey != nil, "it asks for its key instead of pretending to work")
    #expect(s.providerPickedForMe)
    #expect(store.string(forKey: "provider") == ModelChoice.defaultProvider, "saved, so the next launch keeps the pick")
}

/// What an install from before the three engines had saved. A provider that is
/// gone becomes Qwen, and its company is asked about; one that stays, stays.
@MainActor @Test func anInstallWithARemovedProviderMovesToQwenAndAsksForItsCompany() {
    for old in ["OpenAI", "OpenRouter", "ChatGPT plan", "Demo", nil] {
        let (_, store) = freshState(suite: "ai.rafi.app.first-model-migration")
        store.set(old, forKey: "provider")
        store.set("gpt-6-luna", forKey: "model")
        store.set("openai-realtime:gpt-realtime", forKey: "liveProvider")
        store.set(true, forKey: "onboarded")
        store.set(["OpenAI"], forKey: "disclosureRecipients")
        let s = AppState(store: store)
        #expect(s.provider == ModelChoice.defaultProvider && s.providerPickedForMe, "\(old ?? "nil")")
        #expect(s.providerSpec == "dashscope:qwen3.8-omni-flash")
        #expect(!s.disclosureAccepted && s.disclosureText.contains("Alibaba Cloud"))
        #expect(store.object(forKey: "model") == nil && store.object(forKey: "liveProvider") == nil)
    }
}

@MainActor @Test func anInstallOnQwenKeepsItsProviderAndConsentAndGetsQwensOwnModel() {
    let (_, store) = freshState(suite: "ai.rafi.app.first-model-kept")
    store.set("Alibaba DashScope", forKey: "provider")
    store.set("deepseek-v4.1-flash-1017", forKey: "model")
    store.set(false, forKey: "providerPickedForMe")
    store.set(["Alibaba Cloud"], forKey: "disclosureRecipients")
    let s = AppState(store: store)
    #expect(s.provider == "Alibaba DashScope" && !s.providerPickedForMe && s.disclosureAccepted)
    #expect(s.providerSpec == "dashscope:qwen3.8-omni-flash")
}

/// The old plain consent flag counts for the provider it was given for, never
/// for the one that replaced it.
@MainActor @Test func legacyConsentNeverNamesACompanyTheUserDidNotSee() {
    for (provider, accepted) in [("Gemini", true), ("OpenAI", false)] {
        let (_, store) = freshState(suite: "ai.rafi.app.first-model-legacy")
        store.set(provider, forKey: "provider")
        store.set(true, forKey: "disclosureAccepted")
        #expect(AppState(store: store).disclosureAccepted == accepted, "\(provider)")
    }
}

@MainActor @Test func anotherEngineIsAskedAboutBeforeAnythingIsSent() {
    let (s, _) = freshState()
    s.consent = Disclosure.Consent(accepted: Set(s.recipients()))
    s.chooseModel("Gemini")
    var disclosures = 0
    s.showDisclosure = { disclosures += 1 }
    s.connect()
    #expect(!s.disclosureAccepted && disclosures == 1 && s.session == nil)
    #expect(s.disclosureText.contains("Google"))
}

@MainActor @Test func theUsersChoiceSurvivesTheNextLaunch() {
    let (s, store) = freshState(suite: "ai.rafi.app.first-model-relaunch")
    s.chooseModel(s.provider)  // tapping the card the app had picked counts too
    #expect(!s.providerPickedForMe)
    s.chooseModel("Gemini")
    let next = AppState(store: store)
    #expect(next.provider == "Gemini" && !next.providerPickedForMe)
}

@MainActor @Test func anInstallLeftOnGemmaMovesToAnEngineThatIsOffered() {
    let (_, store) = freshState(suite: "ai.rafi.app.first-model-gemma-off")
    store.set("Local", forKey: "provider")
    let next = AppState(store: store)
    #expect(BrainLaunch.providers.contains { $0.name == next.provider } && next.providerPickedForMe)
}

@MainActor @Test func savingAKeySelectsItsProviderOnlyWhileTheAppPicked() {
    let (s, _) = freshState()
    s.keySaved(account: "GEMINI_API_KEY")
    #expect(s.provider == "Gemini")
    let (chosen, _) = freshState()
    chosen.chooseModel(ModelChoice.defaultProvider)
    chosen.keySaved(account: "GEMINI_API_KEY")
    #expect(chosen.provider == ModelChoice.defaultProvider, "the user's own choice stays")
}
