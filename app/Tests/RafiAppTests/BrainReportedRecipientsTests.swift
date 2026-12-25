import Foundation
import Testing
@testable import RafiApp
@testable import RafiClient
@testable import RafiCore

/// A brain started by hand with another company's key in
/// its shell may use that company for the safety check. The
/// app names what the brain reports in `session.created`, and closes the
/// session before sending anything to a company the user has not accepted.
@MainActor
struct BrainReportedRecipientsTests {
    /// The app on `provider`, with consent for exactly what its own
    /// settings name, and a session that reports `created`.
    func connected(_ created: SessionCreated, provider: String = "Local")
        -> (AppState, ClientSession, () -> Int) {
        let state = onboardingState()
        state.provider = provider
        state.consent = Disclosure.Consent(accepted: Set(state.recipients()))
        #expect(state.disclosureAccepted)
        var disclosed = 0
        state.showDisclosure = { disclosed += 1 }
        state.pendingText = ["open Notes"]
        let s = ClientSession(config: SessionConfig())
        state.session = s
        state.status = .connecting
        state.wire(s)
        s.events.connected(created)
        return (state, s, { disclosed })
    }

    @Test func aBrainUsingAnotherCompanyClosesAndAsks() {
        let (state, _, disclosed) = connected(SessionCreated(
            session: "s-hand", provider: "ollama:gemma4", decider: "gemini-decision",
))
        #expect(state.recipients() == ["Google"])
        #expect(state.disclosureText.contains("Google"))
        #expect(!state.disclosureAccepted && state.needsDisclosure && disclosed() == 1)
        #expect(state.session == nil && state.status == .off)
        #expect(state.pendingText == ["open Notes"])  // not sent; waits for the answer

        // Accepting asks the brain again; this time Google is accepted.
        state.consent.accept(state.recipients())
        #expect(state.consent.covers(["Google"]))
    }


    /// The default setup: the brain the app starts reports
    /// nothing the consent does not already cover.
    @Test func theDefaultSetupConnectsWithoutAskingAgain() {
        let (state, s, disclosed) = connected(SessionCreated(
            session: "s-app", provider: "dashscope:qwen3.8-omni-flash", decider: "local",
), provider: "Alibaba DashScope")
        #expect(state.recipients() == ["Alibaba Cloud"])
        #expect(state.disclosureAccepted && disclosed() == 0)
        #expect(state.status == .connected && state.session === s)
    }

    @Test func aBrainThatStaysHereConnects() {
        let (state, s, disclosed) = connected(SessionCreated(
            session: "s-loc", provider: "ollama:gemma4", decider: "local",
))
        #expect(state.recipients().isEmpty)
        #expect(state.disclosureAccepted && disclosed() == 0)
        #expect(state.status == .connected && state.session === s)
        #expect(state.pendingText.isEmpty)  // sent
    }

}
