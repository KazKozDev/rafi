import AppKit
import RafiClient
import RafiCore
import SwiftUI

/// What Rafi is, and what helps to report a problem.
struct SettingsAbout: View {
    @ObservedObject var state: AppState
    @ViewState private var reportNote: String?

    /// The names, the author's line included, share one column.
    static let nameWidth: CGFloat = 50
    static let columnGap: CGFloat = 20

    private static let whatItIs = "A voice agent for your Mac. Say what you need: Rafi hears you, looks at the screen and does it with the mouse and keyboard. Say stop at any moment."

    var body: some View {
        Text(Self.whatItIs).lineSpacing(4).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leading, horizontalSpacing: Self.columnGap, verticalSpacing: 10) {
            line("Version") { Text(Rafi.version).textSelection(.enabled) }
            line("License") { Text("Free for noncommercial use") }
            line("Logs") { TextLink("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([state.brain.logURL]) } }
            line("Report", note: "Versions, permissions and the latest logs, without your keys.") {
                VStack(alignment: .leading, spacing: 2) {
                    TextLink("Copy") { reportNote = state.copyReport() ? "Copied. Read it before you share it." : "Could not copy." }
                        .accessibilityLabel("Copy diagnostic report")
                    if let reportNote { Text(reportNote).font(T.caption).foregroundStyle(P.ink2) }
                }
            }
        }
    }

    private func line(_ name: String, note: String? = nil, @ViewBuilder value: () -> some View) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            RowTitle(title: name, note: note).frame(minWidth: Self.nameWidth, alignment: .leading)
            value().foregroundStyle(P.ink2)
        }
    }
}

/// Who made Rafi, at the bottom of About. Opens the GitHub profile.
struct AuthorLink: View {
    private static let github = URL(string: "https://github.com/KazKozDev")!

    var body: some View {
        HStack(spacing: SettingsAbout.columnGap) {
            Text("GitHub").foregroundStyle(P.ink).frame(minWidth: SettingsAbout.nameWidth, alignment: .leading)
            TextLink("KazKozDev", underlined: false) { NSWorkspace.shared.open(Self.github) }
                .foregroundStyle(P.ink2).accessibilityLabel("KazKozDev on GitHub")
        }
        .font(T.body)
    }
}

/// Words that can be pressed, with the hand cursor of a link.
private struct TextLink: View {
    let title: String
    let underlined: Bool
    let action: () -> Void
    init(_ title: String, underlined: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.underlined = underlined
        self.action = action
    }

    var body: some View {
        Button(action: action) { Text(title).underline(underlined).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .onContinuousHover { phase in
                if case .active = phase { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            }
    }
}
