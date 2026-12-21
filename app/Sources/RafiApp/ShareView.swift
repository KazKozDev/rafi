import RafiClient
import RafiCore
import SwiftUI

/// Shared by setup and the consent window. Show every recipient exactly once.
struct SharingSummary: View {
    @ObservedObject var state: AppState

    var body: some View {
        let recipients = state.shownRecipients
        let local = recipients.isEmpty
        let localAudio = local || (state.voiceStaysLocal && !((state.live || state.wantsLive) && state.usesQwenLive))
        let added = state.consent.accepted == nil ? [] : state.consent.unaccepted(recipients)
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: local ? "lock.fill" : "cloud").frame(width: 20)
                VStack(alignment: .leading, spacing: 5) {
                    if local {
                        Text("Only on this Mac")
                    } else {
                        ForEach(recipients, id: \.self) { name in
                            HStack {
                                Text(name).fixedSize(horizontal: false, vertical: true)
                                if added.contains(name) {
                                    Text("New").font(T.caption).foregroundStyle(P.ink2)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(P.ink.opacity(0.09), in: Capsule())
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }.font(T.command)
            Divider()
            row("display", state.captureMode == .screen ? "Screen and app text" : "Selected app and its text",
                local ? "Local" : "Shared")
            row("mic", "Voice", localAudio ? "On this Mac" : "Shared")
            if state.companion.memoryEnabled {
                row("clock.arrow.circlepath", "Recent tasks and preferences", local ? "On this Mac" : "Sent with requests")
            }
        }
        .font(T.body).foregroundStyle(P.ink)
        .padding(16)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .obLabel(state.disclosureText)
        .accessibilityHint(state.disclosureNewLine ?? "")
    }

    private func row(_ icon: String, _ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(P.ink2)
            Text(name).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(value).font(T.label).foregroundStyle(P.ink2).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DisclosureView: View {
    @ObservedObject var state: AppState
    var done: () -> Void = {}
    @ViewState var apps: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                RafiMark().frame(width: 24, height: 24)
                Text("Rafi").font(T.title)
                Spacer()
                Text("Data access").font(T.label).foregroundStyle(P.ink2)
            }
            SharingSummary(state: state)
            HStack(spacing: 12) {
                OBSegments(label: "Share", options: [(CaptureMode.screen, "Whole screen"), (CaptureMode.app, "One app")],
                           selection: $state.captureMode)
                Spacer()
                Button(state.shownRecipients.isEmpty ? "Continue" : "Allow sharing") {
                    state.acceptDisclosure()
                    done()
                }.buttonStyle(PrimaryButton())
                    .disabled(state.captureMode == .app && state.sharedApp == nil)
            }
            if state.captureMode == .app {
                Picker("App", selection: $state.privateApp) {
                    Text("Choose an app").tag("")
                    ForEach(apps, id: \.self) { Text($0).tag($0) }
                }
            }
        }
        .foregroundStyle(P.ink).font(T.body)
        .padding(24).padding(.top, 16).ignoresSafeArea()
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .background(P.surface)
        .onAppear { apps = SettingsView.appChoices(state.privateApp) }
    }
}
