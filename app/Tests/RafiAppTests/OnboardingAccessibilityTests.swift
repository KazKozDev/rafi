import AppKit
import RafiClient
import RafiCore
import SwiftUI
import Testing
@testable import RafiApp

// MARK: - Contrast (WCAG 2.1 AA)

@Test func onboardingTextMeetsAAContrastInLightAndDark() {
    #expect(abs(OB.contrast(0x000000, 0xFFFFFF) - 21) < 0.01)
    for p in OB.textPairs {
        let light = OB.contrast(p.text.light, p.on.light)
        let dark = OB.contrast(p.text.dark, p.on.dark)
        #expect(light >= 4.5, "\(p.name), light: \(light)")
        #expect(dark >= 4.5, "\(p.name), dark: \(dark)")
    }
}

@Test func heroTextAndControlsStandOut() {
    // The welcome's words sit on the sky; every stop of it passes AA.
    for stop in OB.skyLight { #expect(OB.contrast(OB.heroInkHex.light, stop) >= 4.5) }
    for stop in OB.skyDark { #expect(OB.contrast(OB.heroInkHex.dark, stop) >= 4.5) }
    // Buttons and selected borders against the page: 3:1 for non-text (WCAG 1.4.11).
    #expect(OB.contrast(OB.actionHex.light, OB.surfaceHex.light) >= 3)
    #expect(OB.contrast(OB.actionHex.dark, OB.surfaceHex.dark) >= 3)
    #expect(OB.contrast(OB.okHex.light, OB.cardHex.light) >= 3)
    #expect(OB.contrast(OB.okHex.dark, OB.cardHex.dark) >= 3)
}

// MARK: - VoiceOver labels on every screen
//
// SwiftUI builds its AppKit accessibility tree only for a connected
// accessibility client, so a test process sees an empty tree. Instead every
// onboarding control sets its label and hint through `obControl` (and every
// heading or status through `obLabel`), which records what it set while the
// real view body runs. Each screen is rendered once and the record checked.

@MainActor
func onboardingState() -> AppState {
    KeychainStore.service = "ai.rafi.onboarding-tests"  // never the real keys
    let suite = "ai.rafi.app.onboarding-tests"
    let store = UserDefaults(suiteName: suite)!  // never the real settings
    store.removePersistentDomain(forName: suite)
    HistoryStore.enabled = false  // never the user's own history
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.provider = "Gemini"
    s.voiceOn = true
    s.consent = Disclosure.Consent(accepted: Set(s.recipients()))
    return s
}

/// Renders one screen and returns what it gave VoiceOver. Yields the main
/// actor first, so tests in other suites waiting on the main queue keep running.
@MainActor
func spoken(_ step: OnboardingStep, _ state: AppState) async -> [OBAccessibilityLog.Entry] {
    try? await Task.sleep(nanoseconds: 2_000_000)
    _ = NSApplication.shared
    OBAccessibilityLog.entries = []
    OBAccessibilityLog.recording = true
    defer { OBAccessibilityLog.recording = false }
    let r = ImageRenderer(content: OnboardingView(state: state, flow: .walked(to: step), previewGrants: [true, false, false])
        .environment(\.onboardingStatic, true))
    r.scale = 0.25  // only the view bodies matter here, not the pixels
    let image = r.cgImage
    #expect(image != nil, "\(step.name): did not render")
    return OBAccessibilityLog.entries
}

/// What each screen must give VoiceOver, controls and text.
let expectedLabels: [OnboardingStep: [String]] = [
    .agent: ["Step 1 of 3: Agent", "Pick your model", "See it work first: try scroll down", "Gemini Live: selected",
             "Use Qwen Omni", "Gemini API key", "Check and save key", "Skip", "Continue"],
    .share: ["Step 1 of 3: Agent, what is sent", "Data access", "Rafi sends your screen", "Back", "Allow sharing"],
    .permissions: ["Step 2 of 3: Permissions", "Let Rafi see, hear and act", "\(ControlPermission.name()): ", "Screen Recording: ",
                   "Microphone: ", "Back", "Continue"],
    .voice: ["Step 3 of 3: Voice", "Talk to it", "Also speak replies", "Skip", "Continue"],
    .practice: ["Practice, optional", "Try it safely", "Show me", "Practice: ", "on your screen",
                "Press Escape twice to stop everything", "asks first", "to open Rafi from any app",
                "Open Rafi at login", "Remember my recent tasks", "Back", "Done"],
]

@MainActor
@Test func everyOnboardingScreenGivesVoiceOverLabelsAndHints() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let entries = await spoken(step, state)
        let labels = entries.map(\.label)
        #expect(entries.contains { $0.control }, "\(step.name): no controls")
        for want in expectedLabels[step] ?? [] {
            #expect(labels.contains { $0.contains(want) }, "\(step.name): nothing labelled \"\(want)\"")
        }
        for e in entries {
            #expect(!e.label.isEmpty, "\(step.name): an element with no label")
            if e.control { #expect(!(e.hint ?? "").isEmpty, "\(step.name): \"\(e.label)\" has no hint") }
        }
    }
}

@MainActor
@Test func skipIsNeverOfferedOnTheDisclosureOrPermissions() async {
    let state = onboardingState()
    for step in OnboardingStep.allCases {
        let offersSkip = await spoken(step, state).contains { $0.control && $0.label == "Skip" }
        #expect(offersSkip == OnboardingFlow.walked(to: step).canSkip, "\(step.name)")
        if step == .share || step == .permissions { #expect(!offersSkip, "\(step.name) offers Skip") }
    }
}

@MainActor
@Test func theDisclosureShownIsTheDisclosureTextWordForWord() async {
    let state = onboardingState()
    let entries = await spoken(.share, state)
    #expect(entries.contains { $0.label == state.disclosureText })
}

@MainActor
@Test func theAgentPageAsksForAKeyOrSaysWhatToInstall() async {
    let state = onboardingState()
    state.provider = "Local"
    let labels = await spoken(.agent, state).map(\.label)
    #expect(labels.contains("Use Qwen Omni") && !labels.contains { $0.contains("Gemma 4") }, "Gemma is not offered")
    #expect(!labels.contains { $0.contains("API key") }, "Gemma needs none")
}

@MainActor
@Test func theDisclosureFitsItsWindow() {
    let state = onboardingState()
    state.brainReportsSpecs = ["dashscope:test"]
    state.companion.memoryEnabled = true
    let size = NSHostingView(rootView: DisclosureView(state: state)).fittingSize
    #expect(size.width == 480)
    #expect(size.height > 200 && size.height < 420)
}
