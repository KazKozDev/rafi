import RafiClient
import RafiCore
import SwiftUI

/// The floating panel: the orb. An answer, a question or a problem is written
/// in the shape it stretches into.
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var moved: () -> Void = {}
    var menu: () -> NSMenu? = { nil }
    var maximumHeight: CGFloat?

    func makeController() -> NSHostingController<PopoverView> {
        let host = NSHostingController(rootView: self)
        host.sizingOptions = [.preferredContentSize]
        host.view.setFrameSize(host.preferredContentSize)
        return host
    }

    /// The window is as small as the orb while there is nothing to read, so it
    /// never takes a click meant for what is under it. It gets its full size
    /// before the shape grows, and gives it back after the shape has shrunk.
    @State private var stretched = false
    @State private var held: CGFloat = 0
    @State private var confirming = false
    private var hasCard: Bool { confirming || problem != nil || state.answer != nil }
    private var wide: Bool { stretched || state.commandOpen || hasCard }
    private static let row = OrbView.height - 2 * OrbMotion.margin

    var body: some View {
        VStack(spacing: 0) {
            if state.commandOpen { Color.clear.frame(height: Self.row).allowsHitTesting(false) }
            if hasCard {
                ViewThatFits(in: .vertical) {
                    card.fixedSize(horizontal: false, vertical: true)
                    ScrollView { card }.scrollBounceBehavior(.basedOnSize)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { held = $0 }
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.2)), removal: .identity))
            } else if stretched, held > 0 {
                Color.clear.frame(height: held).allowsHitTesting(false)
            }
        }
        .frame(width: wide ? OrbMotion.openWidth : Self.row)
        .frame(minHeight: Self.row)
        .padding(.vertical, OrbMotion.margin)
        .padding(.horizontal, wide ? (OrbView.openWidth - OrbMotion.openWidth) / 2 : OrbMotion.margin)
        .background {
            OrbBar(state: state, openSettings: openSettings, openHistory: openHistory, moved: moved, menu: menu,
                   closed: { stretched = false }, card: hasCard, flat: { held = 0 })
        }
        .frame(maxHeight: maximumHeight ?? 700, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, .dark)
        .onReceive(state.overlay.model.$confirm) { confirming = $0 != nil }
        .onChange(of: state.commandOpen || hasCard, initial: true) { _, open in if open { stretched = true } }
    }

    private var problem: String? {
        guard case .unreachable = state.status else { return nil }
        return state.brainNote
    }

    /// What is written in the shape the orb stretches into.
    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            HUDConfirmation(model: state.overlay.model)
            if let problem { notice(problem) }
            if let a = state.answer { answer(a) }
        }
        .font(T.prompt)
        .foregroundStyle(P.ink)
        .padding(.horizontal, 24)
        .padding(.vertical, 15)
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 10) {
            Text(text).lineLimit(2)
            Spacer(minLength: 0)
            Button("Retry") { state.connect() }.buttonStyle(SecondaryButton())
        }
    }

    private func answer(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            HStack(spacing: 2) {
                glyph("doc.on.doc", "Copy") { state.copyAnswer() }
                if !state.answerIsProblem { glyph("text.cursor", "Insert into the current field") { state.insertAnswer() } }
                glyph("xmark", "Close") { state.answer = nil }
            }
        }
    }

    private func glyph(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }
            .buttonStyle(GlyphButton()).help(label).accessibilityLabel(label)
    }
}

private struct HUDConfirmation: View {
    @ObservedObject var model: BuddyModel

    var body: some View {
        if let c = model.confirm {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                HStack(spacing: 10) {
                    Text(c.summary).frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(Int(ceil(c.remaining(at: BuddyModel.now)))) s").foregroundStyle(P.ink2).monospacedDigit()
                    Button("Cancel") { model.answerConfirm(false) }.buttonStyle(SecondaryButton())
                    Button("Confirm") {
                        guard model.confirm?.id == c.id else { return }
                        model.answerConfirm(true, source: .click)
                    }.buttonStyle(PrimaryButton())
                }
            }
        }
    }
}
