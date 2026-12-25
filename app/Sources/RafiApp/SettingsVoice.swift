import RafiClient
import RafiCore
import SwiftUI

struct SettingsVoice: View {
    @ObservedObject var state: AppState
    @ViewState private var nameDraft = ""
    @ViewState private var microphones: [AudioInputDevice] = []
    @ViewState private var micProblem: String?
    @ViewState private var sample = VoiceSample()
    @ViewState private var sampleFailed = false

    private static let switchGap: CGFloat = 10
    static let timeouts: [(title: String, seconds: TimeInterval)] = [("30 seconds", 30), ("1 minute", 60), ("2 minutes", 120), ("5 minutes", 300)]

    var body: some View {
        wakeWord
        input
        output
            .onReceive(SettingsView.closing) { _ in
                saveName()
                state.forgetMicTest()
                sample.stop()
            }
    }

    private var wakeWord: some View {
        PageSection {
            PageRow("Wake word", note: "Wake word detection runs locally on your Mac.") {
                HStack(spacing: Self.switchGap) {
                    TextField("", text: $nameDraft).rowField(width: PageLook.controlWidth - SwitchKnob.width - Self.switchGap)
                        .accessibilityLabel("Wake word").onSubmit(saveName)
                        .disabled(!state.listensForName).opacity(state.listensForName ? 1 : PageLook.disabledOpacity)
                    Toggle("Listen for the wake word", isOn: $state.listensForName).toggleStyle(CanopySwitch(alone: true))
                }
            }
            PageToggle("Continuous conversation",
                       note: "Go on without the wake word. Your model gets the text, to tell if it is for Rafi.",
                       isOn: Binding(get: { state.companion.followUp != nil },
                                     set: { state.companion.followUp = $0 ? FollowUp.standardWindow : nil }))
                .disabled(!state.listensForName)
            PageRow("Conversation timeout") {
                let window = state.companion.followUp ?? FollowUp.standardWindow
                RowMenu("Conversation timeout", shown: Self.timeouts.first { $0.seconds == window }?.title ?? formatDuration(window),
                        selection: Binding(get: { window }, set: { state.companion.followUp = $0 })) {
                    ForEach(Self.timeouts, id: \.seconds) { Text($0.title).tag($0.seconds) }
                }
            }
            .disabled(!state.listensForName || state.companion.followUp == nil)
            if let problem = state.standbyProblem {
                PageRow(problem) { Button("Try again") { state.startStandby() } }
            }
        }
        .onAppear { nameDraft = state.wakeName }
        .onDisappear(perform: saveName)
    }

    private func saveName() {
        guard nameDraft != state.wakeName else { return }
        state.wakeName = WakePhrase.normalized(nameDraft).isEmpty ? WakePhrase.standard : nameDraft
        nameDraft = state.wakeName
    }

    private var input: some View {
        PageSection {
            PageRow("Microphone") { microphonePicker }
            PageRow("Recognition language") {
                RowMenu("Recognition language", shown: BrainLaunch.Voice.languages.first { $0.code == state.voiceLanguage }?.name ?? state.voiceLanguage, selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
            }
            PageRow("Microphone level", status: micProblem) {
                HStack(spacing: PageLook.besideGap) {
                    if let level = state.micTestLevel { LevelBar(level: level) }
                    Button(state.micTestLevel == nil ? "Test" : "Stop") { state.micTestLevel == nil ? startTest() : state.stopMicTest() }
                        .accessibilityLabel(state.micTestLevel == nil ? "Test microphone" : "Stop microphone test")
                    if state.micTestLevel == nil, let sound = state.micTestSound {
                        Button { micProblem = sample.play(sound) ? nil : "The recording cannot be played." } label: { Image(systemName: "play.fill") }
                            .buttonStyle(GlyphButton()).help("Play the recording").accessibilityLabel("Play the microphone test")
                    }
                }
            }
        }
        .onAppear { microphones = state.microphones.inputDevices() }
        .onDisappear { state.forgetMicTest() }
    }

    private func startTest() {
        guard state.readPermissions().microphone == .allowed else {
            micProblem = "Allow the microphone in Privacy & Security."
            return
        }
        sample.stop()  // else it would be recorded
        state.startMicTest()
        micProblem = state.micTestLevel == nil ? "The microphone is unavailable." : nil
    }

    private var microphonePicker: some View {
        let chosen = state.companion.microphoneUID ?? ""
        let shown = chosen.isEmpty ? "System default" : microphones.first { $0.uid == chosen }?.name ?? "Not connected"
        return RowMenu("Microphone", shown: shown, selection: Binding(get: { chosen }, set: {
            state.forgetMicTest()
            state.companion.microphoneUID = $0.isEmpty ? nil : $0
            state.restartStandby()
        })) {
            Text("System default").tag("")
            ForEach(microphones) { Text($0.name).tag($0.uid) }
            if !chosen.isEmpty, !microphones.contains(where: { $0.uid == chosen }) {
                Text("Not connected").tag(chosen)
            }
        }
    }

    private var output: some View {
        PageSection {
            PageToggle("Speak responses aloud", note: state.voiceNote, isOn: $state.voiceOn)
            if state.usesQwenLive {
                PageRow("Voice", note: "A new voice is heard from the next request on.", status: sampleFailed ? "The sample cannot be played." : nil) {
                    // The list and the button together are as wide as the controls above.
                    HStack(spacing: PageLook.besideGap) {
                        RowMenu("Voice", shown: LiveVoice.all.first { $0.id == state.liveVoiceName }?.title ?? state.liveVoiceName,
                                width: PageLook.besideButtonWidth, selection: $state.liveVoiceName) {
                            ForEach(LiveVoice.Kind.allCases, id: \.self) { kind in
                                Section(kind.rawValue) {
                                    ForEach(LiveVoice.all.filter { $0.kind == kind }) { Text($0.title).tag($0.id) }
                                }
                            }
                        }
                        preview
                    }
                }
                .disabled(!state.voiceOn)
                PageRow("Volume") {
                    Slider(value: $state.companion.voiceVolume, in: 0...1).tint(P.accent).labelsHidden().frame(width: PageLook.controlWidth)
                        .accessibilityLabel("Volume")
                }
                .disabled(!state.voiceOn)
            }
        }
        .onDisappear { sample.stop() }
    }

    private var preview: some View {
        let url = AppResources.voiceSample(state.liveVoiceName)
        return Button { if let url { sampleFailed = !sample.play(url, volume: state.companion.voiceVolume) } } label: { Image(systemName: "play.fill") }
            .buttonStyle(GlyphButton()).disabled(url == nil).help("Preview").accessibilityLabel("Preview voice")
    }
}

/// How loud the microphone hears, as a filling bar.
private struct LevelBar: View {
    let level: Double
    private static let width: CGFloat = 120, height: CGFloat = 6

    var body: some View {
        Capsule().fill(P.fillStrong).frame(width: Self.width, height: Self.height)
            .overlay(alignment: .leading) { Capsule().fill(P.landed).frame(width: Self.width * min(1, max(0, level))) }
            .animation(.linear(duration: Theme.Duration.fast), value: level)
            .accessibilityElement().accessibilityLabel("Microphone level").accessibilityValue("\(Int(level * 100)) percent")
    }
}
