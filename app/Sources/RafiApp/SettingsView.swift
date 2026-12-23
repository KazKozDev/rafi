import Combine
import RafiClient
import RafiCore
import SwiftUI

/// The Settings window: the pages on the left, one page on the right.
/// Each page is its own view in Settings<Page>.swift.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, intelligence, voice, behavior, shortcuts, privacy, advanced, about

        var id: String { rawValue }
        /// Below the others, at the end of the list.
        static let last: [Pane] = [.advanced, .about]
        static let main = allCases.filter { !last.contains($0) }

        var title: String {
            switch self {
            case .privacy: return "Privacy & Security"
            case .about: return "About Rafi"
            default: return rawValue.capitalized
            }
        }

        /// Resources/Icons; `symbol` stands in when the app runs without its bundle.
        var image: NSImage? { Self.images[self] }
        private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { pane in
            AppResources.icon(pane.rawValue.capitalized).map { (pane, $0) }
        })

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .intelligence: return "brain.head.profile"
            case .voice: return "waveform"
            case .behavior: return "cursorarrow.motionlines"
            case .shortcuts: return "command"
            case .privacy: return "hand.raised"
            case .advanced: return "wrench.and.screwdriver"
            case .about: return "info.circle"
            }
        }
    }

    private static let size = NSSize(width: 820, height: 620)
    private static let sidebarWidth: CGFloat = 190
    /// The desktop shows through the rest, a little.
    private static let sidebarTint = 0.85
    private static let titleBar: CGFloat = 28
    /// Under the title bar, which is empty.
    private static let top: CGFloat = 12
    /// Room for the title bar and the Dock on a small screen.
    private static let screenMargin: CGFloat = 64

    @ObservedObject var state: AppState
    @ViewState var pane: Pane = .general
    @State private var cursorCleared = false
    @ViewState private var permissions = InputReadiness.Permissions(screenRecording: true, accessibility: true, microphone: .allowed)

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            page
        }
        .background(P.surface)
        .frame(width: Self.size.width,
               height: min(Self.size.height, (NSScreen.main?.visibleFrame.height ?? 750) - Self.screenMargin) - Self.titleBar)
        .onAppear(perform: readPermissions)
        // Back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in readPermissions() }
    }

    /// AppKit keeps a closed window's view, so `onDisappear` alone does not end what a page started.
    static let closing = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
        .filter { ($0.object as? NSWindow)?.title == windowTitle }
    static let windowTitle = "Settings"

    private func readPermissions() { permissions = state.currentPermissions() }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                if let logo = AppResources.logo { Image(nsImage: logo).resizable().frame(width: 24, height: 24).clipShape(Circle()).accessibilityHidden(true) }
                Text("Rafi").font(T.headline).foregroundStyle(P.ink)
            }
            .padding(.horizontal, 8).padding(.bottom, 16)
            tabs(Pane.main)
            Spacer()
            tabs(Pane.last)
            Rectangle().fill(P.hairline).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 8)
            StatusFooter(status: state.settingsStatus(permissions)) { status in
                pane = status.pane
                if status.pane == .advanced, state.status != .connecting { state.connect() }
            }
        }
        .padding(.horizontal, 10).padding(.top, Self.top).padding(.bottom, 10)
        .frame(width: Self.sidebarWidth)
        .background(P.sidebar.opacity(Self.sidebarTint).ignoresSafeArea())
        .background(VisualEffect(material: .sidebar).ignoresSafeArea())
    }

    private func tabs(_ panes: [Pane]) -> some View {
        ForEach(panes) { item in SidebarTab(item: item, selected: item == pane) { pane = item } }
    }

    /// One page: its title, then its sections. The other pages of the app
    /// (setup, data access, history) use the same pieces.
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PageLook.sectionGap) {
                Text(pane.title).font(T.title).foregroundStyle(P.ink).accessibilityAddTraits(.isHeader)
                sections
            }
            .padding([.horizontal, .bottom], PageLook.margin).padding(.top, Self.top)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(pane)  // a new page starts at its top
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(SecondaryButton())
        .toggleStyle(CanopySwitch())
        .font(T.body)
        // macOS puts the cursor in a page's first text field; none is meant to be edited on opening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard !cursorCleared, let window = note.object as? NSWindow, window.title == Self.windowTitle else { return }
            cursorCleared = true
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
    }

    @ViewBuilder private var sections: some View {
        switch pane {
        case .general: SettingsGeneral(state: state, status: state.settingsStatus(permissions))
        case .intelligence: SettingsIntelligence(state: state)
        case .voice: SettingsVoice(state: state)
        case .behavior: SettingsBehavior(state: state)
        case .shortcuts: SettingsShortcuts(state: state)
        case .privacy: SettingsPrivacy(state: state, permissions: permissions, refresh: readPermissions)
        case .advanced: SettingsAdvanced(state: state)
        case .about: SettingsAbout(state: state)
        }
    }
}

private struct SidebarTab: View {
    let item: SettingsView.Pane
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    @ViewBuilder private var icon: some View {
        if let image = item.image {
            Image(nsImage: image).renderingMode(.template).resizable().scaledToFit().padding(1)
        } else {
            Image(systemName: item.symbol).font(.system(size: 15))
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 22, height: 22).foregroundStyle(selected ? .white : P.ink2).accessibilityHidden(true)
                Text(item.title).lineLimit(1)
            }
            .font(T.body)
            .foregroundStyle(selected ? .white : P.ink)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background(selected ? P.accent : hovered ? P.fill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct StatusFooter: View {
    let status: SettingsStatus
    let open: (SettingsStatus) -> Void

    private var colour: Color {
        switch status.level {
        case .ready: return P.landed
        case .busy: return P.ink3
        case .attention: return P.hold
        }
    }

    var body: some View {
        Button { open(status) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(colour).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title).font(T.body).foregroundStyle(P.ink)
                    Text(status.detail).font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
