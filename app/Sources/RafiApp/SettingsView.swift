import RafiClient
import RafiCore
import SwiftUI

/// Keep connection management separate from everyday model choices.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case models = "Models"
        case connection = "Keys"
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

    @ViewState private var customModels = false
    @ViewState private var editProvider = ""
    @ViewState private var editModel = ""
    @ViewState private var editLive = ""

    var modelsPane: some View {
        let selected = state.modelProfile
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Menu {
                    ForEach(ModelProfile.primaryOptions) { option in
                        profileButton(option, selected: selected)
                    }
                    Divider()
                    Menu("Advanced profiles") {
                        ForEach(ModelProfile.advancedOptions) { option in
                            profileButton(option, selected: selected)
                        }
                    }
                    Divider()
                    Button("Choose separately…") { customModels = true }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "cpu").font(T.command)
                        Text(selected.title).font(T.command)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(T.label)
                    }
                    .padding(16).background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
                .accessibilityLabel("Commands and Live: \(selected.title)")

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Commands", systemImage: "keyboard")
                        Spacer()
                        Text(selected.provider == "Local" ? "Ollama on this Mac" : selected.provider)
                            .foregroundStyle(P.ink2)
                    }
                    Divider()
                    HStack {
                        Label("Live", systemImage: "waveform")
                        Spacer()
                        Text(selected.liveTitle).foregroundStyle(P.ink2)
                    }
                    if LiveProviders.usesLocalSTT(selected.live) {
                        Toggle("Open apps and scroll while I speak", isOn: $state.earlyNavigation)
                            .disabled(state.live)
                    } else if selected.live != LiveProviders.qwenOmni {
                        Text(state.voiceKeptLocal ? "Turn off local speech in Voice to use Live." : "Live shares your voice and screen.")
                            .foregroundStyle(state.voiceKeptLocal ? Color.orange : P.ink2)
                    }
                    if let account = missingAccount {
                        Button("Add \(account.name) key") {
                            if let key = account.keyAccount { selectKey(key) }
                            pane = .connection
                        }.buttonStyle(SecondaryButton())
                    }
                }.font(T.headline).padding(.horizontal, 6)

                Divider()
                DisclosureGroup {
                    TextField("How should Rafi respond?", text: $state.customInstructions, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...5).padding(.top, 10)
                    Text("Next session · 2,000 characters").font(T.caption).foregroundStyle(P.ink2)
                } label: {
                    Text("Live instructions").padding(.leading, 6)
                }
                DisclosureGroup(isExpanded: $customModels) {
                    separateModels
                } label: {
                    Text("Choose separately").padding(.leading, 6)
                }
            }
            .font(T.headline).foregroundStyle(P.ink).padding(22)
        }
    }

    @ViewBuilder private func profileButton(_ option: ModelProfile.Option, selected: ModelProfile) -> some View {
        Button {
            state.applyProfile(option.profile)
        } label: {
            if selected == option.profile {
                Label(option.title, systemImage: "checkmark")
            } else {
                Text(option.title)
            }
        }
    }

    private var missingAccount: BrainLaunch.Provider? {
        let command = BrainLaunch.provider(named: state.provider)
        let live = ModelProfile.options.first { $0.profile.live == state.liveProvider }
        let voice = BrainLaunch.provider(named: state.liveProvider == LiveProviders.qwenOmni
            ? "Alibaba DashScope" : live?.profile.provider ?? state.provider)
        return [command, voice].first { p in p.keyAccount.map { !state.keyIsSaved($0) } ?? false }
    }

    private var separateModels: some View {
        VStack(spacing: 12) {
            Picker("Commands model", selection: Binding(get: { editProvider.isEmpty ? state.provider : editProvider }, set: { name in
                editProvider = name
                editModel = ModelChoice.preselectedModel(provider: name)
            })) {
                ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
            }
            TextField("Model ID", text: $editModel)
            HStack {
                Menu("Live model") {
                    ForEach(ModelProfile.liveChoices, id: \.live) { choice in
                        Button {
                            editLive = choice.live
                        } label: {
                            if editLive == choice.live {
                                Label(choice.title, systemImage: "checkmark")
                            } else {
                                Text(choice.title)
                            }
                        }
                    }
                }.fixedSize()
                TextField("Live model ID", text: $editLive)
            }
            let model = editModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let live = editLive.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedLive = LiveProviders.forApp(live)
            let valid = (normalizedLive == live || normalizedLive == LiveProviders.qwenOmni) && live.contains(":") && !live.hasSuffix(":")
            HStack {
                if !valid { Text("Choose a supported Live model.").foregroundStyle(.orange) }
                Spacer()
                Button("Apply") {
                    state.applyProfile(.init(provider: editProvider, model: model, live: normalizedLive))
                }.buttonStyle(PrimaryButton())
                    .disabled(!valid || editProvider.isEmpty || model.isEmpty || (editProvider == state.provider && model == state.model && live == state.liveProvider))
            }
        }.textFieldStyle(.roundedBorder).padding(.top, 12)
            .onChange(of: state.modelProfile, initial: true) { _, profile in
                editProvider = profile.provider
                editModel = profile.model
                editLive = profile.live
            }
    }

    /// Picks the key being edited and clears any half-typed draft for the
    /// previous one, so a paste can never land on the wrong account.
    private func selectKey(_ account: String, replacing: Bool = false) {
        keyAccount = account
        keyDraft = KeychainDraft()
        if replacing { keyDraft.beginReplacement() }
    }

    var connectionPane: some View {
        Form {
            Section(header: FormHeader("API keys")) {
                // No provider picker to choose a model from: this tab only
                // stores keys. Each row says whether its key is saved; Add
                // or Replace opens the field for that row's account below.
                // Which provider the app uses is decided in Models.
                ForEach(BrainLaunch.providers.filter { $0.keyAccount != nil }, id: \.name) { provider in
                    let account = provider.keyAccount ?? ""
                    let saved = KeychainStore.has(account: account)
                    HStack {
                        Text(provider.name)
                        Spacer()
                        Text(saved ? "Saved" : "Not saved")
                            .foregroundStyle(saved ? P.landed : P.ink3).font(T.caption)
                        if account != keyAccount {
                            Button(saved ? "Replace" : "Add") { selectKey(account, replacing: saved) }
                        }
                    }
                }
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

            // The brain server itself lives in System: this tab is keys only.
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

            SpeechRecognitionSection(state: state)

            Section(header: FormHeader("Spoken Replies")) {
                Toggle("Speak replies aloud", isOn: $state.voiceOn)
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
    }

    // MARK: - Controls

    var controlsPane: some View {
        Form {
            Section(header: FormHeader("How Rafi acts")) {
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

            Section(header: FormHeader("Brain server")) {
                LabeledContent("Server URL") {
                    HStack(spacing: 8) {
                        TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 210)
                        if case .unreachable = state.status { Button("Retry") { state.connect() } }
                    }
                }
                Toggle("Start server automatically", isOn: $state.autoStartBrain)
            }

            Section(header: FormHeader("App")) {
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
