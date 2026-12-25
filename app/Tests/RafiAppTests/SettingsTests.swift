import AppKit
import RafiClient
import RafiCore
import Testing
@testable import RafiApp

private let granted = InputReadiness.Permissions(screenRecording: true, accessibility: true, microphone: .allowed)

private func status(_ connection: ConnectionStatus = .connected, keyMissing: Bool = false,
                    _ permissions: InputReadiness.Permissions = granted, needsMicrophone: Bool = true) -> SettingsStatus {
    .of(connection, keyMissing: keyMissing, permissions: permissions, needsMicrophone: needsMicrophone)
}

@Test func settingsPagesAreInOrder() {
    #expect(SettingsView.Pane.allCases.map(\.title)
        == ["General", "Intelligence", "Voice", "Behavior", "Shortcuts", "Privacy", "About"])
}

@Test func settingsStatusNamesWhatIsInTheWayAndWhereToFixIt() {
    #expect(status().title == "Rafi is ready" && status().detail == nil && status().level == .ready)
    let mic = InputReadiness.Permissions(screenRecording: true, accessibility: true, microphone: .denied)
    #expect(status(.connected, mic).detail == "Microphone access missing" && status(.connected, mic).pane == .privacy)
    #expect(status(.connected, mic, needsMicrophone: false).level == .ready, "typing needs no microphone")
    #expect(status(.unreachable("x")).title == "Server offline" && status(.unreachable("x")).pane == .intelligence)
    #expect(status(.unreachable("x")).reconnects && !status().reconnects && !status(.connecting).reconnects)
    #expect(status(.unreachable("x"), keyMissing: true).detail == "API key missing", "the key comes first")
    #expect(status(.connecting).level == .busy)
}

@Test func keyStandingTellsSavedVerifiedAndConnectedApart() {
    typealias S = SettingsKeyRow.Standing
    #expect(S.of(saved: false, verified: true, inUse: true) == .missing)
    #expect(S.of(saved: true, verified: false, inUse: false) == .saved)
    #expect(S.of(saved: true, verified: true, inUse: false) == .verified)
    #expect(S.of(saved: true, verified: true, inUse: true) == .connected)
    #expect(SettingsKeyRow.masked(.init(tail: "4f2a", isOwn: true)) == "••••••••4f2a")
    #expect(SettingsKeyRow.masked(.init(tail: "4f2a", isOwn: false)).contains("~/.pi"))
}

@Test func dataRoutesNameTheCompanyEvenWhileLiveIsOff() {
    func cloud(_ kind: SettingsPrivacy.DataKind) -> String {
        SettingsPrivacy.goes(kind, recipients: ["Alibaba Cloud"], voice: "Alibaba Cloud", memoryOn: true)
    }
    #expect(cloud(.wakeWord) == "This Mac only" && cloud(.history) == "This Mac only")
    #expect(cloud(.screen) == "Alibaba Cloud" && cloud(.memory) == "Alibaba Cloud" && cloud(.voice) == "Alibaba Cloud")
    func off(_ kind: SettingsPrivacy.DataKind) -> String { SettingsPrivacy.goes(kind, recipients: [], voice: nil, memoryOn: false) }
    #expect(off(.memory) == "Not used")
    #expect(SettingsPrivacy.DataKind.allCases.allSatisfy { !off($0).isEmpty })
}

@MainActor @Test func clearingHistoryKeepsTheRunningTaskAndTheMemory() {
    let state = onboardingState()
    let now = Date()
    state.tasks = [TaskRecord(id: "2", title: "now", state: "active", started: now, mode: "background"),
                   TaskRecord(id: "1", title: "old", state: "done", started: now, ended: now, mode: "background")]
    state.clearHistory()
    #expect(state.tasks.map(\.title) == ["now"])
}

@Test func threePointerSpeedsAreDifferent() {
    #expect([0, 0.5, 1].map(AppState.pace(speed:)) == [2, 1, 0.5])
}

@Test func everySettingsPageHasItsIcon() {
    let icons = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/Icons")
    for pane in SettingsView.Pane.allCases {
        #expect(NSImage(contentsOf: icons.appendingPathComponent("\(pane.rawValue.capitalized).svg")) != nil, "\(pane)")
    }
}
