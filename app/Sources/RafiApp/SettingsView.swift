import Combine
import RafiClient
import RafiCore
import SwiftUI

/// The Settings window: the pages on the left, one page on the right.
/// Each page is its own view in Settings<Page>.swift.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, intelligence, voice, behavior, shortcuts, privacy, about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .about: return "About"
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
            case .about: return "info.circle"
            }
        }
    }

    private static let size = NSSize(width: 680, height: 670)
    private static let sidebarWidth: CGFloat = 190
    /// The desktop shows through the rest, a little.
    private static let sidebarTint = 0.85
    private static let titleBar: CGFloat = 28
    /// The drawing in About, and its distance from the bottom.
    private static let wheel: CGFloat = 330, wheelBottom: CGFloat = 92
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
            PaintLine(axis: .vertical)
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
                PaintedMark().frame(width: 22, height: 22)
                Text("Rafi").font(T.page).foregroundStyle(P.ink)
            }
            .frame(height: 18)  // as tall as the page title beside it
            .padding(.horizontal, 8).padding(.bottom, 20)
            ForEach(Pane.allCases) { item in SidebarTab(item: item, selected: item == pane) { pane = item } }
            Spacer()
            BottomStrip {
                StatusFooter(status: state.settingsStatus(permissions)) { status in
                    pane = status.pane
                    if status.reconnects { state.connect() }
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.horizontal, 10).padding(.top, Self.top)
        .frame(width: Self.sidebarWidth)
        .background(P.sidebar.opacity(Self.sidebarTint).ignoresSafeArea())
        .background(VisualEffect(material: .sidebar).ignoresSafeArea())
    }

    /// One page: its title, then its sections. The other pages of the app
    /// (setup, data access, history) use the same pieces.
    private var page: some View {
        FootnotedPage {
            VStack(alignment: .leading, spacing: PageLook.sectionGap) {
                PageTitle(pane.title)
                PageSections { sections }
            }
            .padding(.horizontal, PageLook.margin).padding(.top, Self.top).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(pane)  // a new page starts at its top
        .background(alignment: .bottomTrailing) {
            if pane == .about {
                // It rolls out of the page, above the footnotes.
                WheelDrawing().frame(width: Self.wheel, height: Self.wheel).offset(x: Self.wheel * 0.24, y: -Self.wheelBottom)
            }
        }
        .clipped()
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
        case .general: SettingsGeneral(state: state)
        case .intelligence: SettingsIntelligence(state: state)
        case .voice: SettingsVoice(state: state)
        case .behavior: SettingsBehavior(state: state)
        case .shortcuts: SettingsShortcuts(state: state)
        case .privacy: SettingsPrivacy(state: state, permissions: permissions, refresh: readPermissions)
        case .about: SettingsAbout(state: state)
        }
    }
}

private struct SidebarTab: View {
    let item: SettingsView.Pane
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false
    /// How much honey lies under the chosen page: its name stays easy to read.
    private static let wash = 0.28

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
                icon.frame(width: 22, height: 22).foregroundStyle(selected ? P.ink : P.ink2).accessibilityHidden(true)
                Text(item.title).lineLimit(1)
            }
            .font(T.body)
            .foregroundStyle(P.ink)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: Theme.Radius.field)
                if selected { shape.fill(P.accent.opacity(Self.wash)) } else if hovered { shape.fill(P.fill) }
            }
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
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(colour).frame(width: 6, height: 6)
                    Text(status.title)
                }
                if let detail = status.detail { Text(detail).fixedSize(horizontal: false, vertical: true) }
            }
            .font(T.quiet)
            .foregroundStyle(P.ink2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
