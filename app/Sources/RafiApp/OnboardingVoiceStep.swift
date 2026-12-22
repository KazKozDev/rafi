import RafiClient
import RafiCore
import SwiftUI

/// Step 3, Voice: spoken replies. Your voice streams to the Live model in
/// Live mode; there is no separate speech-to-text step.
extension OnboardingView {
    @ViewBuilder var voiceStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            OBSwitch(title: "Also speak replies", detail: "Read on-screen replies aloud.",
                     isOn: $state.voiceOn, hint: "Turns spoken replies on or off. Answers stay written on screen either way.")
                .pageCard()
            if state.voiceOn {
                Button { state.playTestReply() } label: {
                    Label("Play a test reply", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(SecondaryButton())
                .obControl("Play a test reply", hint: "Speaks one sample line. No microphone needed.")
                Text(voiceNote).font(T.body).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var voiceNote: String {
        if state.voiceEngine == .system { return "Spoken on this Mac. Nothing leaves it." }
        return state.keyIsSaved("OPENAI_API_KEY")
            ? "Each reply's text goes to OpenAI." : "Needs an OpenAI key. Until then it speaks on this Mac."
    }
}
