import RafiClient
import RafiCore
import SwiftUI

/// Rafi-style top-center black floating HUD pill, in the same type and buttons as the pages.
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var closePanel: () -> Void = {}
    var maximumHeight: CGFloat?
    @FocusState var askFocused: Bool

    func makeController() -> NSHostingController<PopoverView> {
        let host = NSHostingController(rootView: self)
        host.sizingOptions = [.preferredContentSize]
        host.view.setFrameSize(host.preferredContentSize)
        return host
    }

    static let width: CGFloat = 620
    private var running: Bool { state.current != nil || state.live }
    private var canSend: Bool { !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            mainPill
            ViewThatFits(in: .vertical) {
                activity.fixedSize(horizontal: false, vertical: true)
                ScrollView { activity }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(6)
        .frame(width: Self.width)
        .frame(maxHeight: maximumHeight ?? 700, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, .dark)
        .onAppear { askFocused = true }
    }

    private var activity: some View {
        VStack(spacing: 8) {
            Color.clear.frame(height: 0)
            HUDConfirmation(model: state.overlay.model)
            if let note = state.brainNote, case .unreachable = state.status {
                noticeBar(note, isError: true)
            }
            if let a = state.answer { answerBar(a) }
        }
    }

    private var mainPill: some View {
        HStack(spacing: 6) {
            Button { state.setLive(!state.live) } label: {
                Image(systemName: state.live ? "waveform" : "mic.fill")
            }
            .buttonStyle(GlyphButton(active: state.live))
            .help(state.liveActionTitle)
            .accessibilityLabel(state.liveActionTitle)

            TextField("", text: $state.draft)
                .accessibilityLabel("Command")
                .textFieldStyle(.plain).font(T.prompt).foregroundStyle(P.ink)
                .overlay(alignment: .leading) {
                    if state.draft.isEmpty {
                        Text(state.promptHint)
                            .font(T.prompt).foregroundStyle(state.live ? P.ink : P.ink2)
                            .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 6).focused($askFocused)
                .onSubmit { state.ask(state.draft) }

            if running {
                Button {
                    if state.current != nil { state.stop() }
                    if state.live { state.setLive(false) }
                } label: {
                    Label("Stop", systemImage: "stop.fill").font(T.body).foregroundStyle(P.cutaway)
                        .padding(.horizontal, ButtonLook.padding).frame(height: ButtonLook.height)
                        .background(P.cutaway.opacity(0.14), in: RoundedRectangle(cornerRadius: Theme.Radius.button))
                }.buttonStyle(.plain).help("Stop · Esc twice")
            } else if canSend {
                Button { state.ask(state.draft) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(GlyphButton(active: true)).help("Send · Return").accessibilityLabel("Send")
            }

            Divider().frame(height: 18).padding(.horizontal, 6)
            icon("clock.arrow.circlepath", "History", openHistory)
            icon("gearshape", "Settings", openSettings)
            icon("xmark", "Hide panel", closePanel)
        }
        .foregroundStyle(P.ink)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(P.surface, in: Capsule())
        .overlay(Capsule().stroke(P.hairlineStrong, lineWidth: 1))
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(GlyphButton()).help(title).accessibilityLabel(title)
    }

    private func noticeBar(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().fill(isError ? Color.orange : Color.green).frame(width: 8, height: 8)
            Text(text)
                .font(T.body)
                .foregroundStyle(P.ink)
                .lineLimit(2)
            Spacer(minLength: 0)
            if case .unreachable = state.status {
                Button("Retry") { state.connect() }
                    .buttonStyle(SecondaryButton())
            }
        }
        .panelCard()
    }

    private func answerBar(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(T.body)
                .foregroundStyle(P.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Button("Copy") { state.copyAnswer() }.buttonStyle(SecondaryButton())
                if !state.answerIsProblem {
                    Button("Insert") { state.insertAnswer() }.buttonStyle(SecondaryButton())
                }
                Spacer()
                Button("Done") { state.answer = nil }.buttonStyle(PrimaryButton())
            }
        }.panelCard()
    }
}

private struct HUDConfirmation: View {
    @ObservedObject var model: BuddyModel

    var body: some View {
        if let c = model.confirm {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Text(c.summary).font(T.headline)
                    HStack {
                        Text("\(Int(ceil(c.remaining(at: BuddyModel.now)))) s")
                        Spacer()
                        Button("Cancel") { model.answerConfirm(false) }.buttonStyle(SecondaryButton())
                        Button("Confirm") {
                            guard model.confirm?.id == c.id else { return }
                            model.answerConfirm(true, source: .click)
                        }.buttonStyle(PrimaryButton())
                    }
                }.foregroundStyle(P.ink).panelCard()
            }
        }
    }
}

private extension View {
    func panelCard() -> some View {
        padding(14).background(P.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.popover))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.popover).stroke(P.hairline, lineWidth: 1))
    }
}
