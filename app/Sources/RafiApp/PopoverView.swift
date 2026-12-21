import RafiClient
import RafiCore
import SwiftUI

/// Rafi-style top-center black floating HUD pill: big, bold, high-contrast.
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
            if state.live && !state.liveCaption.isEmpty {
                Text(state.liveCaption).font(T.command).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(state.liveTiming)
                    .panelCard()
            }
            if let note = state.brainNote, state.status != .connected {
                noticeBar(note, isError: true)
            }
            if let t = state.current { activeTaskBar(t).id(t.id) }
            if let a = state.answer, !state.live || state.liveCaption.isEmpty || state.answerIsProblem {
                answerBar(a)
            }
        }
    }

    private var mainPill: some View {
        HStack(spacing: 6) {
            Button { state.setLive(!state.live) } label: {
                Image(systemName: state.live ? "waveform" : "mic.fill")
            }
            .buttonStyle(PanelIcon(active: state.live, filled: true))
            .help(state.liveActionTitle)
            .accessibilityLabel(state.liveActionTitle)

            TextField("", text: $state.draft)
                .accessibilityLabel("Command")
                .textFieldStyle(.plain).font(T.command).foregroundStyle(.white)
                .overlay(alignment: .leading) {
                    if state.draft.isEmpty {
                        Text(state.live ? (state.liveDetail ?? "Listening…") : "Ask Rafi…")
                            .font(T.command).foregroundStyle(state.live ? P.ink : P.ink2)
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
                    Label("Stop", systemImage: "stop.fill").font(T.label)
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(Color(red: 0.82, green: 0.15, blue: 0.14), in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).help("Stop · Esc twice")
            } else if canSend {
                Button { state.ask(state.draft) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(PanelIcon(active: true)).help("Send · Return").accessibilityLabel("Send")
            }

            Divider().frame(height: 22).padding(.horizontal, 6)
            Menu {
                Picker("Mode", selection: $state.mode) {
                    ForEach(InputMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode).disabled(mode == .drive && !state.driveConsent)
                    }
                }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 7) {
                    Text(state.mode.title).font(T.label)
                    Image(systemName: "chevron.down").font(T.caption)
                }.padding(.horizontal, 12).frame(height: 36)
                    .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 10))
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(state.mode.note).accessibilityLabel("Mode: \(state.mode.title)")
            liveProfileMenu
            icon("clock.arrow.circlepath", "History", openHistory)
            icon("gearshape", "Settings", openSettings)
            icon("xmark", "Hide panel", closePanel)
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(P.surface, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.19), lineWidth: 1))
    }

    private var profileSelection: Binding<ModelProfile> {
        Binding(get: { state.modelProfile }, set: { state.applyProfile($0) })
    }

    private var liveProfileMenu: some View {
        Menu {
            Picker("Live model", selection: profileSelection) {
                ForEach(ModelProfile.primaryOptions) { option in
                    Text(option.title).tag(option.profile)
                }
            }.pickerStyle(.inline)
            Divider()
            Button("All models in Settings…", action: openSettings)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "waveform").font(T.caption)
                Text(state.modelProfile.liveTitle).font(T.label).lineLimit(1)
                Image(systemName: "chevron.down").font(T.caption)
            }.padding(.horizontal, 10).frame(height: 36)
                .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 10))
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Live model: \(state.modelProfile.title)")
            .accessibilityLabel("Live model: \(state.modelProfile.liveTitle)")
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(PanelIcon()).help(title).accessibilityLabel(title)
    }

    private func noticeBar(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().fill(isError ? Color.orange : Color.green).frame(width: 8, height: 8)
            Text(text)
                .font(T.label)
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
            if case .unreachable = state.status {
                Button("Retry") { state.connect() }
                    .buttonStyle(SecondaryButton())
            }
        }
        .panelCard()
    }

    private func stepRow(_ step: Step) -> some View {
        HStack(spacing: 10) {
            StepGlyph(status: step.status)
            Text(step.text).font(T.body).foregroundStyle(step.status == .active ? P.ink : P.ink2)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activeTaskBar(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                    Text(t.title)
                        .font(T.command)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text(elapsed(t.duration))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
                if t.steps.count > 3 {
                    DisclosureGroup("\(t.steps.count - 3) earlier steps") {
                        ForEach(t.steps.dropLast(3)) { stepRow($0) }
                    }.font(T.label).foregroundStyle(P.ink2)
                }
                ForEach(t.steps.suffix(3)) { stepRow($0) }
            }.panelCard()
        }
    }

    private func answerBar(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(T.command)
                .foregroundStyle(.white)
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

    private func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

private struct HUDConfirmation: View {
    @ObservedObject var model: BuddyModel

    var body: some View {
        if let c = model.confirm {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Text(c.summary).font(T.command)
                    HStack {
                        Text("\(Int(ceil(c.remaining(at: BuddyModel.now)))) s")
                        Spacer()
                        Button("Cancel") { model.answerConfirm(false) }.buttonStyle(SecondaryButton())
                        Button("Confirm") {
                            guard model.confirm?.id == c.id else { return }
                            model.answerConfirm(true, source: .click)
                        }.buttonStyle(PrimaryButton())
                    }
                }.foregroundStyle(.white).panelCard()
            }
        }
    }
}

private extension View {
    func panelCard() -> some View {
        padding(16).background(P.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(P.hairline, lineWidth: 1))
    }
}

private struct PanelIcon: ButtonStyle {
    var active = false
    var filled = false
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.command)
            .foregroundStyle(active ? Color.black : hovered ? P.ink : P.ink2)
            .frame(width: 36, height: 36)
            .background(active ? Color.white : hovered || filled ? P.surfaceSunken : .clear, in: Circle())
            .contentShape(Circle()).opacity(configuration.isPressed ? 0.55 : 1)
            .onHover { hovered = $0 }
    }
}
