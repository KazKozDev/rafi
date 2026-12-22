import RafiCore
import Testing
@testable import RafiApp

/// Onboarding offers the same providers as Settings, not its own copy (#759).
@MainActor
@Test func onboardingOffersTheSameProvidersAsSettings() {
    #expect(OnboardingView.manualProviders.map(\.value) == BrainLaunch.offered.map(\.name))
    #expect(OnboardingView.manualProviders.map(\.title) == ["Alibaba DashScope", "Ollama"])
}
