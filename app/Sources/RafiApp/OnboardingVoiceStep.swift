import RafiClient
import RafiCore
import SwiftUI

/// Step 3, Voice: the talk shortcut, then speech to text. The on-device
/// models are the installer from Settings > Voice (`SpeechModels`): size,
/// installed state, the recommended default, download progress and Cancel.
/// Nothing downloads until the user picks a model, and nothing is bundled in
/// the DMG; every file is checked against its SHA-256 by the brain before it
/// counts. Continuing with no model is fine: speech then goes to the cloud,
/// or the user types instead.
extension OnboardingView {
    @ViewBuilder var voiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Hold").font(T.command).foregroundStyle(OB.ink)
                if state.companion.talk == .defaultTalk {
                    OBKeycap(text: "⌃ control")
                    Text("+").font(.title3).foregroundStyle(OB.ink2)
                    OBKeycap(text: "space")
                } else {
                    OBKeycap(text: state.companion.talk.display)
                }
                Text("to talk, in any app.").font(T.command).foregroundStyle(OB.ink)
            }
            .accessibilityElement(children: .ignore)
            .obLabel("Hold \(state.companion.talk.words) to talk, in any app. Change it in Settings > Shortcuts.")

            speechModelList

            OBSwitch(title: "Also speak replies", detail: "Read on-screen replies aloud.",
                     isOn: $state.voiceOn, hint: "Turns spoken replies on or off. Answers stay written on screen either way.")
            if state.voiceOn {
                HStack(spacing: 12) {
                    OBSegments(label: "Reply voice", options: [(SpeechSettings.Engine.system, "On this Mac"), (.openai, "OpenAI")],
                               selection: Binding(get: { state.voiceEngine }, set: { e in
                                   state.voiceEngine = e
                                   state.voiceName = ""
                               }))
                    Button { state.playTestReply() } label: {
                        Label("Play a test reply", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("Play a test reply", hint: "Speaks one sample line in the chosen voice. No microphone needed.")
                }
                Text(voiceNote).font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { if !isStatic { speech.refresh() } }
    }

    var voiceNote: String {
        if state.voiceEngine == .system { return "Spoken on this Mac. Nothing leaves it." }
        return state.keyIsSaved("OPENAI_API_KEY")
            ? "Each reply's text goes to OpenAI." : "Needs an OpenAI key. Until then it speaks on this Mac."
    }

    // MARK: Speech to text

    @ViewBuilder var speechModelList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Speech to text").font(T.headline).foregroundStyle(OB.ink)
                .obLabel("Speech to text").accessibilityAddTraits(.isHeader)
            if !speech.available {
                Text("Local speech requires Python 3.12 or 3.13.")
                    .font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            } else if speech.needsRuntime {
                Text("Install Rafi.dmg for local speech.")
                    .font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                // One recommended model for the chosen language; every other
                // speech model lives under Advanced.
                let recommended = LocalSpeechModel.recommended(language: state.voiceLanguage)
                speechRow(recommended, recommended: true)
                DisclosureGroup("Advanced — other speech models") {
                    VStack(spacing: 0) {
                        ForEach(LocalSpeechModel.all.filter { $0.id != recommended.id }) { m in
                            Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14)
                            speechRow(m)
                        }
                    }.padding(.top, 4)
                }
                .font(T.callout).foregroundStyle(OB.ink2)
                .padding(.horizontal, 12).padding(.vertical, 6)
                Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14)
                cloudRow
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1))
            Text(speechNote).font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var speechNote: String {
        state.speechModel.isEmpty
            ? "You can choose a model later."
            : "Local dictation sends only the transcript to your model."
    }

    func speechRow(_ m: LocalSpeechModel, recommended: Bool = false) -> some View {
        let s = speech.state(m.id)
        let inUse = state.speechModel == m.id && s == .ready
        return HStack(spacing: 12) {
            Image(systemName: inUse ? "checkmark.circle.fill" : "waveform")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(inUse ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(m.name).font(T.headline).foregroundStyle(OB.ink)
                    Text(recommended ? "Recommended · \(m.size)" : m.size).font(T.callout).foregroundStyle(OB.ink2)
                }
                if case .downloading(let p) = s {
                    HStack(spacing: 8) {
                        OBProgressBar(value: p).frame(width: 180)
                        Text("Downloading \(Int(p * 100))%").font(.callout.monospacedDigit()).foregroundStyle(OB.ink2)
                    }
                } else if case .failed(let why) = s {
                    Text(why).font(T.callout).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(m.note).font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            speechAction(m, s, inUse: inUse)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder func speechAction(_ m: LocalSpeechModel, _ s: SpeechModelState, inUse: Bool) -> some View {
        switch s {
        case .checking, .unavailable:
            if speech.available && !speech.needsRuntime && !isStatic { ProgressView().controlSize(.small) }
        case .missing, .failed:
            Button(s == .missing ? "Download" : "Try again") { download(m) }
                .buttonStyle(OBSecondaryButton())
                .disabled(speech.working != nil || speech.needsRuntime || !speech.available)
                .obControl("Download \(m.name)", hint: "Downloads \(m.size) once from Hugging Face, checks every file, then keeps your voice on this Mac")
        case .downloading:
            Button("Cancel") { speech.cancel() }
                .buttonStyle(OBSecondaryButton())
                .obControl("Cancel download", hint: "Stops the \(m.name) download. Nothing half-downloaded is kept.")
        case .ready:
            if inUse {
                OBStatusTag(on: true, onText: "In use").obLabel("\(m.name): in use")
            } else {
                Button("Use") { state.speechModel = m.id }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("Use \(m.name)", hint: "Already on this Mac. Turns your speech into text here.")
            }
        }
    }

    func download(_ m: LocalSpeechModel) {
        speech.install(m.id) { [state] in state.speechModel = m.id }
    }

    var cloudRow: some View {
        let on = state.speechModel.isEmpty
        return HStack(spacing: 12) {
            Image(systemName: on ? "checkmark.circle.fill" : "cloud")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(on ? OB.accentText : OB.ink2)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cloud").font(T.headline).foregroundStyle(OB.ink)
                Text("Sends audio to your approved providers.")
                    .font(T.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if on {
                OBStatusTag(on: true, onText: "In use").obLabel("Cloud speech to text: in use")
            } else {
                Button("Use") { state.speechModel = "" }
                    .buttonStyle(OBSecondaryButton())
                    .obControl("Use cloud speech to text", hint: "Sends your voice with your request instead of keeping it on this Mac")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// A thin progress bar drawn in SwiftUI (so it also renders to PNG).
struct OBProgressBar: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(OB.line)
                Capsule().fill(OB.action).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}
