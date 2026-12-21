import RafiClient
import RafiCore
import SwiftUI

/// Simplified Settings: 4 clean panes, 600 x 440.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case models = "Models"
        case voice = "Voice"
        case controls = "Controls"
        case system = "System"

        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .models: return ("cpu", P.sky)
            case .voice: return ("mic.fill", P.canopy)
            case .controls: return ("slider.horizontal.3", P.hold)
            case .system: return ("gearshape.fill", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    @ViewState var pane: Pane? = .models
    @StateObject var mic = MicrophonePermission()
    @ViewState var keyDraft = KeychainDraft()
    @ViewState var keyAccount = "DASHSCOPE_API_KEY"
    @ViewState var microphoneList: [AudioInputDevice] = []
    @ViewState var launchAtLogin = false
    @ViewState var showAdvancedBrain = false
    @ViewState var showVisualOptions = false

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue).font(T.body)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(150)
        } detail: {
            Group {
                switch pane ?? .models {
                case .models: modelsPane
                case .voice: voicePane
                case .controls: controlsPane
                case .system: systemPane
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .models).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 600, height: 440)
    }

    // MARK: - Models

    var modelsPane: some View {
        Form {
            Section(header: FormHeader("AI Model")) {
                LabeledContent("Provider") {
                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                        state.provider = name
                        state.model = ModelChoice.preselectedModel(provider: name)
                        state.brainSettingsChanged()
                    })) {
                        ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
                    }.labelsHidden().frame(width: 220)
                }
                LabeledContent("Model") {
                    TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 220)
                        .onSubmit { state.brainSettingsChanged() }
                }
                LabeledContent("Live model") {
                    HStack(spacing: 6) {
                        TextField("", text: $state.liveProvider).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 195)
                            .onSubmit { state.brainSettingsChanged() }
                        Menu("Presets") {
                            Button("Alibaba DashScope (DeepSeek V4.1 Flash)") {
                                state.liveProvider = "dashscope-live:deepseek-v4.1-flash-1017"
                                state.brainSettingsChanged()
                            }
                            Button("DeepSeek API (deepseek-flash)") {
                                state.liveProvider = "deepseek-live:deepseek-flash"
                                state.brainSettingsChanged()
                            }
                            Button("DeepInfra (DeepSeek V4.1 Flash)") {
                                state.liveProvider = "deepinfra-live:deepseek-ai/DeepSeek-V4.1-Flash"
                                state.brainSettingsChanged()
                            }
                            Button("Fireworks (DeepSeek V4.1 Flash)") {
                                state.liveProvider = "fireworks-live:accounts/fireworks/models/deepseek-v4.1-flash"
                                state.brainSettingsChanged()
                            }
                            Button("OpenRouter (DeepSeek V4.1 Flash)") {
                                state.liveProvider = "openrouter-live:deepseek/deepseek-v4.1-flash"
                                state.brainSettingsChanged()
                            }
                            Divider()
                            Button("Qwen 3.8 Omni · voice + screen") {
                                state.liveProvider = LiveProviders.qwenOmni
                                state.brainSettingsChanged()
                            }
                            Button("Gemini Duplex · voice + screen") {
                                state.liveProvider = "gemini-duplex:gemini-live-duplex-1"
                                state.brainSettingsChanged()
                            }
                            Button("Gemini Live") {
                                state.liveProvider = "gemini-live:gemini-live-1"
                                state.brainSettingsChanged()
                            }
                            Button("OpenAI Realtime") {
                                state.liveProvider = "openai-realtime:gpt-realtime-2.1"
                                state.brainSettingsChanged()
                            }
                        }.frame(width: 72)
                    }
                }
            }

            Section(header: FormHeader("Live input")) {
                if state.liveProvider == LiveProviders.qwenOmni {
                    Toggle("Allow Qwen Live to send audio and screen to Alibaba Cloud", isOn: $state.allowQwenAudio)
                    Text("Only during Live. Dictation keeps its current settings. Permission resets on model change or app restart.")
                        .font(.caption)
                    Toggle("Speak replies aloud", isOn: $state.voiceOn)
                    if !KeychainStore.has(account: "DASHSCOPE_API_KEY") {
                        Text("Add a DashScope API key below.").foregroundStyle(.orange)
                    }
                } else if LiveProviders.usesLocalSTT(state.liveProvider) {
                    Toggle("Start navigation while I speak", isOn: $state.earlyNavigation)
                        .disabled(state.live)
                    Text("Two matching partial transcripts can scroll or open a known app before you finish. Other actions wait.")
                        .font(.caption)
                } else {
                    Text("Live sends microphone audio and screen frames to the selected provider.")
                    if state.voiceKeptLocal {
                        Text("Local speech is on. To stream audio, turn off local speech in Voice.")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section(header: FormHeader("Custom Instructions")) {
                TextField("Preferences for Live", text: $state.customInstructions, axis: .vertical)
                    .lineLimit(2...5)
                Text("Sent to the Live model on the next connection. First 2,000 characters.").font(.caption)
                Button("Reset memory") { state.clearMemory() }
            }

            Section(header: FormHeader("API Keys")) {
                Picker("Key", selection: $keyAccount) {
                    ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
                }
                .onChange(of: keyAccount) { _, _ in keyDraft = KeychainDraft() }
                if KeychainStore.has(account: keyAccount) && !keyDraft.replacing {
                    LabeledContent("Status") {
                        HStack(spacing: 10) {
                            Text("Saved").foregroundStyle(P.landed)
                            Button("Replace") { keyDraft.beginReplacement() }
                        }
                    }
                } else {
                    HStack {
                        SecureField("Paste API key", text: $keyDraft.value)
                        Button("Save") {
                            if keyDraft.save(using: { KeychainStore.save($0, account: keyAccount) }) {
                                state.keySaved(account: keyAccount)
                            }
                        }.disabled(!keyDraft.canSave)
                    }
                }
            }

            Section {
                DisclosureGroup("Advanced connection", isExpanded: $showAdvancedBrain) {
                    LabeledContent("Brain URL") {
                        HStack(spacing: 8) {
                            TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 210)
                            if case .unreachable = state.status { Button("Retry") { state.connect() } }
                        }
                    }
                    Toggle("Start local brain automatically", isOn: $state.autoStartBrain)
                }
            }
        }
    }

    // MARK: - Voice

    var voicePane: some View {
        Form {
            Section(header: FormHeader("Speech Input")) {
                Picker("Microphone", selection: Binding(get: { state.companion.microphoneUID ?? "" },
                                                        set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 })) {
                    Text("System default").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                }
                Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                Toggle("Local Whisper GPU server (127.0.0.1:8178)", isOn: Binding(get: { state.voiceLocal }, set: { state.setVoiceLocal($0) }))
            }

            Section(header: FormHeader("Spoken Replies")) {
                Toggle("Speak replies aloud", isOn: $state.voiceOn)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    // MARK: - Controls

    var controlsPane: some View {
        Form {
            Section(header: FormHeader("Mode & Safety")) {
                LabeledContent("Input mode") {
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 280)
                }
                Toggle("Allow Drive mode (real mouse & keyboard)", isOn: $state.driveConsent)
                Toggle("Ask before risky actions (send, delete, pay)", isOn: $state.confirmRisky)
                HStack {
                    Text("Speed")
                    Spacer()
                    Text("Careful").font(T.caption).foregroundStyle(P.ink3)
                    Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 140)
                    Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                }
            }

            Section(header: FormHeader("Shortcuts")) {
                LabeledContent("Push to talk") {
                    ShortcutRecorder(current: state.companion.talk, others: [state.companion.stop, state.companion.open],
                                     clearable: false) { s in
                        if let s { state.companion.talk = s }
                    }
                }
                LabeledContent("Open menu") {
                    ShortcutRecorder(current: state.companion.open, others: [state.companion.talk, state.companion.stop],
                                     clearable: true) { s in
                        state.companion.open = s
                    }
                }
                LabeledContent("Emergency stop") { Keycap(text: "Esc Esc") }
            }
        }
    }

    // MARK: - System

    var systemPane: some View {
        Form {
            Section(header: FormHeader("Permissions")) {
                let granted = state.currentPermissions()
                permissionRow("Screen Recording", granted.screenRecordingWorks) {
                    PermissionsModel.open("Privacy_ScreenCapture")
                }
                permissionRow(ControlPermission.name(), granted.accessibility) {
                    PermissionsModel.open("Privacy_Accessibility")
                }
                permissionRow("Microphone", mic.status == .authorized,
                              button: mic.status == .notDetermined ? "Allow" : "Open") {
                    Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
                }
                .disabled(mic.requesting)
                .onAppear { mic.refresh() }
            }

            Section(header: FormHeader("Privacy")) {
                Picker("Share", selection: $state.captureMode) {
                    Text("Whole screen").tag(CaptureMode.screen)
                    Text("One app only").tag(CaptureMode.app)
                }
                if state.captureMode == .app {
                    Picker("App", selection: $state.privateApp) {
                        Text("Pick an app").tag("")
                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                    }
                }
            }

            Section {
                DisclosureGroup("Visual & Startup", isExpanded: $showVisualOptions) {
                    Toggle("Open at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                        state.loginItem.set(on)
                        launchAtLogin = state.loginItem.isOn
                    }))
                    Toggle("Show cursor buddy", isOn: $state.showBuddy)
                    Toggle("Follow cursor when idle", isOn: $state.followCursor)
                    Toggle("Allow drawing overlays on screen", isOn: $state.drawingOn)
                    Button("Clear memory") { state.clearMemory() }
                }
            }
        }
        .onAppear { launchAtLogin = state.loginItem.isOn }
    }

    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String = "Open", action: @escaping () -> Void) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                Button(button, action: action)
            }
        }
    }
}
