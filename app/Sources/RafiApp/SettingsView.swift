import RafiClient
import RafiCore
import SwiftUI

/// The Settings window: one page per tab.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case models = "Models"
        case voice = "Voice"
        case controls = "Controls"
        case system = "System"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .models: return "cpu"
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
    @ViewState var keyEditing = false
    @State private var nameDraft = ""
    @State private var cursorCleared = false
    @FocusState private var keyFieldFocused: Bool
    @ViewState var keysVersion = 0
    /// Per Keychain account: what the last key check said.
    @ViewState private var keyNotes: [String: String] = [:]
    @ViewState private var checkingKeys: Set<String> = []
    /// A key the company could not be asked about: Enter again saves it.
    @ViewState private var uncheckedKey: String?
    @ViewState var microphoneList: [AudioInputDevice] = []
    @ViewState var launchAtLogin = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    RafiMark().frame(width: 18, height: 18)
                    Text("Rafi").font(T.headline)
                }.padding(.horizontal, 8).padding(.bottom, 14)
                ForEach(Pane.allCases) { item in SidebarTab(item: item, selected: item == pane) { pane = item } }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.top, PageLook.margin)
            .frame(width: 170)
            .background(P.sidebar)
            Divider()
            Group {
                switch pane ?? .models {
                case .models: page { modelsPane }
                case .voice: page { voicePane }
                case .controls: page { controlsPane }
                case .system: page { systemPane }
                }
            }
            .buttonStyle(SecondaryButton())
            .font(T.body)
            .background(P.surface)
            .toggleStyle(CanopySwitch())
        }
        .background(P.surface)
        .tint(.gray)
        .frame(width: 760, height: min(610, (NSScreen.main?.visibleFrame.height ?? 750) - 64))
    }

    /// One tab: its title, then its sections. The other pages of the app
    /// (setup, data access, history) use the same pieces.
    private func page<C: View>(@ViewBuilder _ sections: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PageLook.sectionGap) {
                Text((pane ?? .models).rawValue).font(T.title).foregroundStyle(P.ink)
                    .accessibilityAddTraits(.isHeader)
                sections()
            }
            .padding(PageLook.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        // macOS puts the cursor in a page's first text field; none is meant to be edited on opening.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard !cursorCleared, let window = note.object as? NSWindow, window.title == "Settings" else { return }
            cursorCleared = true
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
    }

    // MARK: - Models

    @ViewBuilder var modelsPane: some View {
        profileSection
        keySection
    }

    private var profileSection: some View {
        let selected = state.modelProfile
        return PageSection {
            PageRow("Profile") {
                Picker("Profile", selection: Binding(get: { selected }, set: { state.applyProfile($0) })) {
                    ForEach(ModelProfile.options) { Text($0.title).tag($0.profile) }
                    if !ModelProfile.options.contains(where: { $0.profile == selected }) {
                        Divider()
                        Text(selected.title).tag(selected)
                    }
                }
                .rowPicker()
            }
            PageRow("Commands") {
                Text(selected.provider == "Local" ? "Ollama on this Mac" : selected.provider).foregroundStyle(P.ink2)
            }
            PageRow("Live", note: selected.live == LiveProviders.qwenOmni ? nil : "Shares your voice and screen.") {
                Text(selected.liveTitle).foregroundStyle(P.ink2)
            }
        }
    }

    /// Picks the key being edited and clears any half-typed draft for the
    /// previous one, so a paste can never land on the wrong account.
    private func selectKey(_ account: String) {
        // Commit a key typed for the previous row instead of dropping it.
        if keyEditing, keyAccount != account {
            saveKey(keyAccount)
        }
        keyAccount = account
        keyDraft = KeychainDraft()
        keyEditing = true
        keyFieldFocused = true
    }

    private func saveKey(_ account: String) {
        let key = keyDraft.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !checkingKeys.contains(account),
              let provider = BrainLaunch.providers.first(where: { $0.keyAccount == account })?.name else { return }
        if uncheckedKey == key { return storeKey(key, account: account) }
        checkingKeys.insert(account)
        keyNotes[account] = "Checking…"
        Task { @MainActor in
            let base = KeyCheck.vendor(provider: provider).flatMap { state.brainBaseURL(vendor: $0) }
            let cleartext = ProcessInfo.processInfo.environment["RAFI_ALLOW_CLEARTEXT_BASE_URL"] == "1"
            let verdict = await KeyCheck.check(provider: provider, key: key, baseURL: base, allowCleartext: cleartext,
                                               send: { await OnboardingView.send($0) })
            // Cancelled meanwhile (the note is cleared): save nothing.
            guard checkingKeys.remove(account) != nil else { return }
            if verdict.saves { return storeKey(key, account: account) }
            uncheckedKey = verdict == .unreachable ? key : nil
            keyNotes[account] = verdict == .unreachable
                ? "Could not check the key. Press Enter again to save it anyway." : verdict.message
        }
    }

    private func storeKey(_ key: String, account: String) {
        guard KeychainStore.save(key, account: account) else {
            keyNotes[account] = "The Keychain did not save this key. Try again."
            return
        }
        keyNotes[account] = nil
        uncheckedKey = nil
        state.keySaved(account: account)
        if keyAccount == account {
            keyEditing = false
            keyDraft = KeychainDraft()
        }
        keysVersion += 1
    }

    private func removeKey(_ account: String) {
        guard KeychainStore.delete(account: account) else {
            keyNotes[account] = "The Keychain did not remove this key. Try again."
            return
        }
        keyNotes[account] = nil
        state.keyRemoved(account: account)
        keyEditing = false
        keyDraft = KeychainDraft()
        keysVersion += 1
    }

    private func cancelKeyEdit() {
        checkingKeys.remove(keyAccount)
        keyNotes[keyAccount] = nil
        uncheckedKey = nil
        keyEditing = false
        keyDraft = KeychainDraft()
    }

    /// [+] opens the key field right in the row, [×] removes a saved key.
    private var keySection: some View {
        PageSection("API key") {
            ForEach(BrainLaunch.offered.filter { $0.keyAccount != nil }, id: \.name) { provider in
                keyRow(provider.name, account: provider.keyAccount ?? "")
            }
        }
        .id(keysVersion)
    }

    private func keyRow(_ name: String, account: String) -> some View {
        let saved = KeychainStore.has(account: account)
        let editing = keyEditing && keyAccount == account && !saved
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(name).foregroundStyle(P.ink)
                Spacer(minLength: 12)
                if saved {
                    Text("Saved").foregroundStyle(P.ink2)
                    keyGlyph("xmark", "Remove \(name) key") { removeKey(account) }
                } else if editing {
                    keyGlyph("xmark", "Cancel") { cancelKeyEdit() }
                } else {
                    keyGlyph("plus", "Add \(name) key") { selectKey(account) }
                }
            }
            if editing {
                // Just the field: Enter saves the key.
                SecureField("Paste API key", text: $keyDraft.value)
                    .textFieldStyle(.roundedBorder)
                    .focused($keyFieldFocused)
                    .onSubmit { saveKey(account) }
            }
            if let note = keyNotes[account] {
                Text(note).font(T.caption).foregroundStyle(P.ink2)
            }
        }
        .pageRow()
    }

    private func keyGlyph(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(GlyphButton()).help(label).accessibilityLabel(label)
    }

    // MARK: - Voice

    @ViewBuilder var voicePane: some View {
        PageSection {
            Toggle("Listen for the name", isOn: $state.listensForName).pageRow()
            PageRow("Name", note: "Recognised on this Mac. Your voice is sent only after it, or after the microphone button.") {
                TextField("", text: $nameDraft).textFieldStyle(.roundedBorder).frame(width: 150)
                    .accessibilityLabel("Name")
                    .onSubmit { state.wakeName = WakePhrase.normalized(nameDraft).isEmpty ? WakePhrase.standard : nameDraft
                                nameDraft = state.wakeName }
            }
            PageRow("Go on without the name",
                    note: "For 2 minutes after a spoken task, the text of what you say goes to your model to tell whether it is for Rafi.") {
                EmptyView()
            }
            if let problem = state.standbyProblem {
                PageRow(problem) { Button("Try again") { state.startStandby() } }
            }
        }
        .onAppear { nameDraft = state.wakeName }
        PageSection("Speech input") {
            PageRow("Microphone") {
                let chosen = state.companion.microphoneUID ?? ""
                Picker("Microphone", selection: Binding(get: { chosen }, set: {
                    state.companion.microphoneUID = $0.isEmpty ? nil : $0
                    state.restartStandby()
                })) {
                    Text("System default").tag("")
                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                    if !chosen.isEmpty, !microphoneList.contains(where: { $0.uid == chosen }) {
                        Text("Not connected").tag(chosen)
                    }
                }
                .rowPicker()
            }
            PageRow("Language") {
                Picker("Language", selection: Binding(get: { state.voiceLanguage }, set: { code in
                    state.voiceLanguage = code
                    state.brainSettingsChanged()
                })) {
                    ForEach(BrainLaunch.Voice.languages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .rowPicker()
            }
        }
        .onAppear { microphoneList = state.microphones.inputDevices() }
        PageSection("Spoken replies") {
            Toggle("Speak replies aloud", isOn: $state.voiceOn).pageRow()
        }
    }

    // MARK: - Controls

    @ViewBuilder var controlsPane: some View {
        PageSection {
            Toggle("Confirm risky actions", isOn: $state.confirmRisky).pageRow()
            PageRow("Speed") {
                HStack(spacing: 8) {
                    Text("Careful").font(T.caption).foregroundStyle(P.ink2)
                    Slider(value: $state.speed, in: 0...1, step: 0.5).labelsHidden().frame(width: 120)
                    Text("Fast").font(T.caption).foregroundStyle(P.ink2)
                }
            }
        }
        PageSection("Shortcuts") {
            PageRow("Open menu") {
                ShortcutRecorder(current: state.companion.open, others: [state.companion.stop],
                                 clearable: true) { s in
                    state.companion.open = s
                }
            }
            PageRow("Emergency stop") { Keycap(text: "Esc Esc") }
        }
    }

    // MARK: - System

    @ViewBuilder var systemPane: some View {
        let granted = state.currentPermissions()
        PageSection {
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
        }
        .onAppear {
            mic.refresh()
            launchAtLogin = state.loginItem.isOn
        }
        PageSection("Brain server") {
            PageRow("Server URL") {
                HStack(spacing: 8) {
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                        .accessibilityLabel("Server URL")
                    if case .unreachable = state.status { Button("Retry") { state.connect() } }
                }
            }
            Toggle("Start server automatically", isOn: $state.autoStartBrain).pageRow()
        }
        PageSection("App") {
            Toggle("Open at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                state.loginItem.set(on)
                launchAtLogin = state.loginItem.isOn
            })).pageRow()
            Toggle("Show Rafi cursor", isOn: $state.showBuddy).pageRow()
            Toggle("Follow cursor when idle", isOn: $state.followCursor).pageRow()
            Toggle("Show drawings", isOn: $state.drawingOn).pageRow()
            PageRow("Memory of recent tasks") { Button("Clear") { state.clearMemory() }.accessibilityLabel("Clear memory") }
        }
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String = "Open", action: @escaping () -> Void) -> some View {
        PageRow(name) {
            HStack(spacing: 10) {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                    .accessibilityLabel(ok ? "Allowed" : "Not allowed")
                Button(button, action: action).accessibilityLabel("\(button) \(name)")
            }
        }
    }
}

private struct SidebarTab: View {
    let item: SettingsView.Pane
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: item.icon).frame(width: 18)
                Text(item.rawValue)
            }
            .font(T.body)
            .foregroundStyle(selected || hovered ? P.ink : P.ink2)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(selected ? P.fill : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.button))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
