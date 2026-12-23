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
            if state.voiceOn, let url = AppResources.voiceSample(state.liveVoiceName), state.usesQwenLive {
                Button { _ = sample.play(url, volume: state.companion.voiceVolume) } label: {
                    Label("Play the voice", systemImage: "speaker.wave.2.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(SecondaryButton())
                .obControl("Play the voice", hint: "Plays one sample line. No microphone needed.")
            }
            if let note = state.voiceNote {
                Text(note).font(T.body).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
