import Foundation
import RafiCore
import Testing
@testable import RafiApp

/// Regression: during Run onboarding again, picking Fully local or Demo
/// changed the setting but not the running brain, so frames kept going to the
/// old cloud company while the menu bar said they stayed on this Mac.

@Test func aChangeRestartsTheAppsBrainReconnectsAnOtherOneAndOnFirstRunDoesNothing() {
    #expect(BrainLaunch.settingsChange(brainRunning: true, sessionOpen: true) == .restart)
    #expect(BrainLaunch.settingsChange(brainRunning: true, sessionOpen: false) == .restart)
    #expect(BrainLaunch.settingsChange(brainRunning: false, sessionOpen: true) == .reconnect)
    #expect(BrainLaunch.settingsChange(brainRunning: false, sessionOpen: false) == .nothing)
}

@MainActor
@Test func pickingAModelInOnboardingAppliesItToTheRunningBrain() {
    let state = onboardingState()
    var applied = 0
    state.applyBrainSettings = { applied += 1 }

    state.chooseModel("Local")
    #expect(state.provider == "Local")
    #expect(state.model == BrainLaunch.provider(named: "Local").defaultModel)
    #expect(applied == 1)

    state.chooseModel("Gemini")
    #expect(state.provider == "Gemini")
    #expect(applied == 2)

    state.chooseModel("Anthropic")
    #expect(applied == 3)

    // The same provider again changes nothing and restarts nothing.
    state.chooseModel("Anthropic")
    #expect(applied == 3)
}

@MainActor
@Test func onFirstRunAModelChangeConnectsNothing() {
    let state = onboardingState()
    state.consent = Disclosure.Consent()  // first run: nothing accepted yet
    #expect(state.session == nil && !state.brain.running)

    state.chooseModel("Local")
    state.chooseModel("Gemini")

    // Had it connected, the disclosure would have been asked for.
    #expect(state.session == nil)
    #expect(!state.needsDisclosure)
    #expect(state.status == .off)
    #expect(!state.brain.running)
}

@MainActor
@Test func spokenRepliesStayOffForUpgradingUsersAndKeepAnExplicitChoice() {
    let suite = "ai.rafi.app.voice-default-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    store.set("OpenAI", forKey: "provider")  // an install from before, never touched voice
    #expect(!AppState(store: store).voiceOn)
    store.set(true, forKey: "voiceOn")  // someone who turned it on keeps it
    #expect(AppState(store: store).voiceOn)
}

/// The Live model's voice follows Speak replies: off by default, on only for
/// someone who turned spoken replies on, and never in a quiet session.
@MainActor
@Test func liveVoiceIsOptInLikeSpokenReplies() {
    let suite = "ai.rafi.app.live-voice-default-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    #expect(!AppState(store: store).liveVoice)
    store.set(true, forKey: "voiceOn")
    let on = AppState(store: store)
    #expect(on.liveVoice)
    on.quietSessions = true
    #expect(!on.liveVoice)
}

/// Tests run in parallel: each passes its own store, and the global
/// `AppState.store` is neither read nor written by that state.
@MainActor
@Test func anInjectedStoreIsTheOnlyOneTheStateReadsAndWrites() {
    let suite = "ai.rafi.app.injected-store-tests"
    guard let store = UserDefaults(suiteName: suite) else { return }
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let marker = "injected-\(UUID().uuidString)"
    store.set(marker, forKey: "brainURL")
    let state = AppState(store: store)
    #expect(state.brainURL == marker)
    state.model = marker
    #expect(store.string(forKey: "model") == marker)
    #expect(AppState.store.string(forKey: "model") != marker)
}

/// Private mode is gone: who shared one app only is asked again before the
/// whole screen goes anywhere; everyone else keeps the consent they gave.
@MainActor
@Test func anInstallLeftOnPrivateModeIsAskedAgain() throws {
    let suite = "ai.rafi.app.private-mode-tests"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    for (mode, asked) in [("app", true), ("screen", false)] {
        store.removePersistentDomain(forName: suite)
        store.set("OpenAI", forKey: "provider")
        store.set(true, forKey: "onboarded")
        store.set(["OpenAI", "Google"], forKey: "disclosureRecipients")
        store.set(mode, forKey: "captureMode")
        store.set("Safari", forKey: "privateApp")
        let state = AppState(store: store)
        #expect((state.consent.accepted == nil) == asked, "\(mode)")
        #expect(state.disclosureAccepted == !asked, "\(mode)")
        #expect(store.object(forKey: "captureMode") == nil && store.object(forKey: "privateApp") == nil)
        // Only the first launch after the update asks: the answer sticks.
        state.consent.accept(["OpenAI", "Google"])
        #expect(AppState(store: store).disclosureAccepted, "\(mode)")
    }
}
