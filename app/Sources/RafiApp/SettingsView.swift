import RafiClient
import RafiCore
import SwiftUI

/// Keep connection management separate from everyday model choices.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case models = "Models"
        case connection = "Connection"
        case voice = "Voice"
        case controls = "Controls"
        case system = "System"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .models: return "cpu"
            case .connection: return "key"
            case .voice: return "mic.fill"
            case .controls: return "slider.horizontal.3"
            case .system: return "gearshape"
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
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    RafiMark().frame(width: 21, height: 21)
                    Text("Rafi").font(T.command)
                }.padding(.horizontal, 10).padding(.bottom, 18)
                ForEach(Pane.allCases) { item in
                    Button { pane = item } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon).frame(width: 19)
                            Text(item.rawValue)
                        }
                        .font(T.headline)
                        .foregroundStyle(item == pane ? P.ink : P.ink2)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .background(item == pane ? P.ink.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(item == pane ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.top, 22)
            .frame(width: 170)
            .background(Color(white: 0.055))
            Divider()
            Group {
                switch pane ?? .models {
                case .models: modelsPane
                case .connection: connectionPane
                case .voice: voicePane
                case .controls: controlsPane
                case .system: systemPane
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)
            .buttonStyle(SecondaryButton())
            .font(T.body)
            .scrollContentBackground(.hidden)
            .background(P.surface)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .models).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.top, 22).padding(.bottom, 6)
                    .background(P.surface)
            }
        }
        .background(P.surface)
        .tint(.gray)
        .frame(width: 760, height: min(610, (NSScreen.main?.visibleFrame.height ?? 750) - 64))
    }

    // MARK: - Models

    var modelsPane: some View {
        Form {
            Section(header: FormHeader("Provider")) {
                LabeledContent("Provider") {
                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                        state.provider = name
                        state.model = ModelChoice.preselectedModel(provider: name)
                        state.brainSettingsChanged()
                    })) {
                        ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
                    }.labelsHidden().frame(width: 270)
                }
                LabeledContent("Model") {
                    TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 270)
                        .onSubmit { state.brainSettingsChanged() }
                }
                LabeledContent("Live model") {
                    HStack(spacing: 6) {
                        TextField("", text: $state.liveProvider).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 302)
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
                        }.fixedSize()
                    }
                }
            }

            Section(header: FormHeader("Live input")) {
                if state.liveProvider == LiveProviders.qwenOmni {
                    Toggle("Share audio and screen with Alibaba Cloud", isOn: $state.allowQwenAudio)
                    Text("Live only. Resets on restart or model change.")
                        .font(T.caption)
                    Toggle("Speak replies aloud", isOn: $state.voiceOn)
                    if !KeychainStore.has(account: "DASHSCOPE_API_KEY") {
                        Text("Add a DashScope key in Connection.").foregroundStyle(.orange)
                    }
                } else if LiveProviders.usesLocalSTT(state.liveProvider) {
                    Toggle("Start navigation while I speak", isOn: $state.earlyNavigation)
                        .disabled(state.live)
                    Text("Only scrolling and opening apps can start early.")
                        .font(T.caption)
                } else {
                    Text("Shares audio and screen during Live.")
                    if state.voiceKeptLocal {
                        Text("Turn off local speech in Voice to use Live.")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section(header: FormHeader("Custom Instructions")) {
                TextField("Preferences for Live", text: $state.customInstructions, axis: .vertical)
                    .lineLimit(2...5)
                Text("Next session · 2,000 characters").font(T.caption)
            }
        }
    }

    var connectionPane: some View {
        Form {
            Section(header: FormHeader("API keys")) {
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
                    LabeledContent("Server URL") {
                        HStack(spacing: 8) {
                            TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 210)
                            if case .unreachable = state.status { Button("Retry") { state.connect() } }
                        }
                    }
                    Toggle("Start server automatically", isOn: $state.autoStartBrain)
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
                Toggle("Local Whisper", isOn: Binding(get: { state.voiceLocal }, set: { state.setVoiceLocal($0) }))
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
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 376)
                }
                Toggle("Allow mouse and keyboard control", isOn: $state.driveConsent)
                Toggle("Confirm risky actions", isOn: $state.confirmRisky)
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
                    Toggle("Show Rafi cursor", isOn: $state.showBuddy)
                    Toggle("Follow cursor when idle", isOn: $state.followCursor)
                    Toggle("Show drawings", isOn: $state.drawingOn)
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
