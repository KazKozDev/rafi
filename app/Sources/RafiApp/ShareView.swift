import RafiClient
import RafiCore
import SwiftUI

/// Shared by setup and the consent window. Show every recipient exactly once.
struct SharingSummary: View {
    @ObservedObject var state: AppState

    var body: some View {
        let recipients = state.shownRecipients
        let local = recipients.isEmpty
        let localAudio = local
        let added = state.consent.accepted == nil ? [] : state.consent.unaccepted(recipients)
        VStack(alignment: .leading, spacing: 0) {
            if local {
                PageRow("Only on this Mac", icon: "lock.fill") { EmptyView() }
            } else {
                ForEach(recipients, id: \.self) { name in
                    PageRow(name, icon: "cloud", note: "Receives what is listed below") {
                        if added.contains(name) { Text("New").foregroundStyle(P.ink2) }
                    }
                }
            }
            row("display", "Screen and app text", local ? "Local" : "Shared")
            row("mic", "Voice", localAudio ? "On this Mac" : "Shared")
            if state.companion.memoryEnabled {
                row("clock.arrow.circlepath", "Recent tasks and preferences", local ? "On this Mac" : "Sent with requests")
            }
        }
        .pageCard()
        .accessibilityElement(children: .ignore)
        .obLabel(state.disclosureText)
        .accessibilityHint(state.disclosureNewLine ?? "")
    }

    private func row(_ icon: String, _ name: String, _ value: String) -> some View {
        PageRow(name, icon: icon) { Text(value).foregroundStyle(P.ink2).multilineTextAlignment(.trailing) }
    }
}

struct DisclosureView: View {
    @ObservedObject var state: AppState
    var done: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Data access").font(T.title).accessibilityAddTraits(.isHeader)
            SharingSummary(state: state)
            HStack(spacing: 12) {
                Spacer()
                Button(state.shownRecipients.isEmpty ? "Continue" : "Allow sharing") {
                    state.acceptDisclosure()
                    done()
                }.buttonStyle(PrimaryButton())
            }
        }
        .foregroundStyle(P.ink).font(T.body)
        .padding(PageLook.margin).padding(.top, 16).ignoresSafeArea()
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .background(P.surface)
    }
}
