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

    private var isActive: Bool {
        state.live || state.listening || state.current != nil || state.menuBarActivity.isActive
    }

    private var modeShortLabel: String {
        switch state.mode {
        case .drive: return "DRIVE"
        case .background: return "BG"
        case .guide: return "GUIDE"
        case .dryRun: return "DRY"
        }
    }

    private func cycleMode() {
        let order: [InputMode] = state.driveConsent ? [.drive, .background, .guide, .dryRun] : [.background, .guide, .dryRun]
        if let idx = order.firstIndex(of: state.mode) {
            state.mode = order[(idx + 1) % order.count]
        } else {
            state.mode = order.first ?? .background
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            mainPill
            HUDConfirmation(model: state.overlay.model)
            if state.live && !state.liveCaption.isEmpty {
                Text(state.liveCaption)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white).lineLimit(5).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(.black, in: RoundedRectangle(cornerRadius: 18))
            }
            if state.live && !state.liveTiming.isEmpty {
                Text(state.liveTiming)
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black, in: Capsule())
            }
            if let note = state.brainNote, state.status != .connected {
                noticeBar(note, isError: true)
            }
            if let t = state.current {
                activeTaskBar(t)
            }
            if let a = state.answer, !state.live || state.liveCaption.isEmpty || state.answerIsProblem {
                answerBar(a)
            }
        }
        .padding(6)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.clear)
        .preferredColorScheme(.dark)
    }

    /// Top-center obsidian black pill bar (Rafi-style, big & bold).
    private var mainPill: some View {
        HStack(spacing: 12) {
            // Live / Voice primary button
            Button {
                state.setLive(!state.live)
            } label: {
                ZStack {
                    Circle()
                        .fill(state.live ? Color(.sRGB, red: 1.0, green: 0.27, blue: 0.23, opacity: 1) : Color.white.opacity(0.14))
                    Image(systemName: state.live ? "waveform" : "mic.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .help(state.live ? "Выключить Live" : "Включить Live (видео + голос + действия)")

            // Big bold text input / live status
            TextField("", text: $state.draft)
            .accessibilityLabel("Команда Rafi")
            .overlay(alignment: .leading) {
                if state.draft.isEmpty {
                    Text(state.live ? (state.liveDetail ?? "Слушаю…") : "Управлять компьютером…")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Color.white.opacity(state.live ? 1 : 0.72))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(.white)
            .focused($askFocused)
            .onSubmit {
                let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { state.ask(text) }
            }

            // Prominent Stop button while running or Live
            if state.current != nil || state.live {
                Button {
                    if state.current != nil { state.stop() }
                    if state.live { state.setLive(false) }
                } label: {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(.white).frame(width: 9, height: 9)
                        Text("STOP").font(.system(size: 12, weight: .heavy)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 11).frame(height: 30)
                    .background(Capsule().fill(Color(.sRGB, red: 0.92, green: 0.22, blue: 0.2, opacity: 1)))
                }
                .buttonStyle(.plain)
                .help("Остановить (Esc × 2)")
            }

            if state.mode != .guide {
                Button { state.mode = .guide } label: {
                    Image(systemName: "graduationcap.fill").foregroundStyle(.white)
                }.buttonStyle(.plain).help("GUIDE · показать без кликов")
            }

            // Compact mode pill button
            Button(action: cycleMode) {
                Text(modeShortLabel)
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(state.mode == .drive ? .black : .white)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(Capsule().fill(state.mode == .drive ? Color.white : Color.white.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .help("Переключить режим: \(state.mode.title)")

            // Settings button
            Button(action: openSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("Настройки")

            // Close pill button
            Button(action: closePanel) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help("Скрыть панель")
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(
            Capsule()
                .fill(Color(.sRGB, red: 0.05, green: 0.05, blue: 0.06, opacity: 0.96))
        )
        .overlay(
            Capsule()
                .stroke(
                    state.live
                        ? Color(.sRGB, red: 1.0, green: 0.35, blue: 0.25, opacity: 0.75)
                        : Color.white.opacity(0.16),
                    lineWidth: state.live ? 1.5 : 1
                )
        )
        .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 8)
    }

    private func noticeBar(_ text: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().fill(isError ? Color.orange : Color.green).frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
            if case .unreachable = state.status {
                Button("Retry") { state.connect() }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.18)))
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.sRGB, red: 0.07, green: 0.07, blue: 0.08, opacity: 0.96)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
    }

    private func activeTaskBar(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                    Text(t.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text(elapsed(t.duration))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.7))
                }
                if let activeStep = t.steps.last(where: { $0.status == .active }) ?? t.steps.last {
                    Text(activeStep.text)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color(.sRGB, red: 0.06, green: 0.06, blue: 0.07, opacity: 0.96)))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
        }
    }

    private func answerBar(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Button("Copy") { state.copyAnswer() }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.16)))
                    .buttonStyle(.plain)
                if !state.answerIsProblem {
                    Button("Insert") { state.insertAnswer() }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .buttonStyle(.plain)
                }
                Spacer()
                Button("OK") { state.answer = nil }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.8))
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(.sRGB, red: 0.06, green: 0.06, blue: 0.07, opacity: 0.96)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
    }

    private func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

private struct HUDConfirmation: View {
    @ObservedObject var model: BuddyModel

    var body: some View {
        if let c = model.confirm {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    Text(c.summary).font(.system(size: 17, weight: .bold))
                    HStack {
                        Text("\(Int(ceil(c.remaining(at: BuddyModel.now)))) s")
                        Spacer()
                        Button("Отмена") { model.answerConfirm(false) }
                        Button("Подтвердить") {
                            guard model.confirm?.id == c.id else { return }
                            model.answerConfirm(true, source: .click)
                        }.buttonStyle(.borderedProminent)
                    }
                }.padding(16).foregroundStyle(.white)
                    .background(.black, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }
}
