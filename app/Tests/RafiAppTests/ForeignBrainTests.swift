import Foundation
import Testing
@testable import RafiApp
@testable import RafiClient
@testable import RafiCore

/// With "Start server automatically" on, a program the app did not start
/// that holds the brain's port gets no session: it could be another user's
/// process or a sandboxed app.
@MainActor
@Test func aListenerTheAppDidNotStartGetsNoSession() {
    let state = onboardingState()
    state.autoStartBrain = true
    state.brainURL = "ws://127.0.0.1:8765/v1/session"
    state.ensureBrain = { _, done in done(.alreadyRunning) }
    state.connect()
    let why = BrainLaunch.foreignListenerNote(url: "ws://127.0.0.1:8765/v1/session")
    #expect(state.session == nil)
    #expect(state.status == .unreachable(why))
    #expect(state.brainNote == why)
}

/// Auto-start on and a local address, but the brain the app started is not
/// running (it exited, or ensure reported it started and it died): no
/// session without the owner proof.
@MainActor
@Test func noSessionWithoutTheOwnBrainsToken() {
    let state = onboardingState()
    state.autoStartBrain = true
    state.brainURL = "ws://localhost:8765/v1/session"
    state.ensureBrain = { _, done in done(.started) }
    state.connect()
    #expect(state.session == nil)
    #expect(state.status == .unreachable(BrainLaunch.ownBrainMissingNote))
}

/// The Connection switch off: a start still under way opens nothing later,
/// no retry follows, and the app's own brain is stopped.
@MainActor
@Test func disconnectingStopsTheBrainAndStaysOff() {
    let state = onboardingState()
    state.autoStartBrain = true
    state.brainURL = "ws://127.0.0.1:8765/v1/session"
    var started: ((BrainProcess.Outcome) -> Void)?
    var stops = 0
    state.ensureBrain = { _, done in started = done }
    state.brainIsRunning = { true }
    state.stopOwnBrain = { stops += 1 }
    state.connect()
    #expect(state.status == .connecting)
    state.disconnect()
    started?(.started)
    #expect(state.status == .off && state.session == nil && state.brainNote == nil && stops == 1)
}
