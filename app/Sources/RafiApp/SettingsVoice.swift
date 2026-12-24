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
        PageSection("Wake word") {
            PageToggle("Listen for the name", note: "Wake word detection runs locally on your Mac.", isOn: $state.listensForName)
            PageRow("Name") {
                TextField("", text: $nameDraft).textFieldStyle(.roundedBorder).frame(width: PageLook.controlWidth)
                    .accessibilityLabel("Name").onSubmit(saveName)
            }
            .disabled(!state.listensForName)
            PageToggle("Continuous conversation",
                       note: "After a spoken task you can go on without the name. Meanwhile the text of what is said goes to your model, to tell whether it is for Rafi.",
                       isOn: Binding(get: { state.companion.followUp != nil },
                                     set: { state.companion.followUp = $0 ? FollowUp.standardWindow : nil }))
                .disabled(!state.listensForName)
            PageRow("Conversation timeout") {
                Picker("Conversation timeout", selection: Binding(get: { state.companion.followUp ?? FollowUp.standardWindow },
                                                                  set: { state.companion.followUp = $0 })) {
                    ForEach(Self.timeouts, id: \.seconds) { Text($0.title).tag($0.seconds) }
                }
                .rowPicker()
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
        PageSection("Speech input") {
            PageRow("Microphone") { microphonePicker }
            PageRow("Recognition language") {
                Picker("Recognition language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .rowPicker()
            }
            PageRow("Microphone level", note: micProblem) {
                HStack(spacing: 10) {
                    if let level = state.micTestLevel {
                        LevelBar(level: level)
                    } else if let sound = state.micTestSound {
                        Button { micProblem = sample.play(sound) ? nil : "The recording cannot be played." } label: { Image(systemName: "play.fill") }
                            .buttonStyle(GlyphButton()).help("Play the recording").accessibilityLabel("Play the microphone test")
                    }
                    Button(state.micTestLevel == nil ? "Test" : "Stop") { state.micTestLevel == nil ? startTest() : state.stopMicTest() }
                        .accessibilityLabel(state.micTestLevel == nil ? "Test microphone" : "Stop microphone test")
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
        return Picker("Microphone", selection: Binding(get: { chosen }, set: {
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
        .rowPicker()
    }

    private var output: some View {
        PageSection("Speech output") {
            PageToggle("Speak responses aloud", note: state.voiceNote, isOn: $state.voiceOn)
            if state.usesQwenLive {
                PageRow("Voice", note: sampleFailed ? "The sample cannot be played." : "Heard from the next request on.") {
                    HStack(spacing: 8) {
                        preview
                        Picker("Voice", selection: $state.liveVoiceName) {
                            ForEach(LiveVoice.Kind.allCases, id: \.self) { kind in
                                Section(kind.rawValue) {
                                    ForEach(LiveVoice.all.filter { $0.kind == kind }) { Text($0.title).tag($0.id) }
                                }
                            }
                        }
                        .rowPicker()
                    }
                }
                .disabled(!state.voiceOn)
                PageRow("Volume") {
                    Slider(value: $state.companion.voiceVolume, in: 0...1).labelsHidden().frame(width: PageLook.controlWidth)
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
