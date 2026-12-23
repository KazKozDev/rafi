import RafiClient
import RafiCore
import SwiftUI

/// One provider's key: its last characters, what is known about it, and a
/// menu to test, replace or remove it.
struct SettingsKeyRow: View {
    /// Saved: it is there. Verified: the company accepted it since the window opened.
    /// Connected: Live is using it now.
    enum Standing: String {
        case missing = "Not set", saved = "Saved", verified = "Verified", connected = "Connected"

        static func of(saved: Bool, verified: Bool, inUse: Bool) -> Standing {
            guard saved else { return .missing }
            return inUse ? .connected : verified ? .verified : .saved
        }
    }

    @ObservedObject var state: AppState
    let provider: String
    let account: String
    @ViewState private var key: KeychainStore.Glimpse?
    @ViewState private var draft = KeychainDraft()
    @ViewState private var editing = false
    @ViewState private var checking = false
    @ViewState private var verified = false
    @ViewState private var note: String?
    /// The company could not be asked about it: Enter again saves it.
    @ViewState private var uncheckedKey: String?
    @FocusState private var focused: Bool

    private var standing: Standing {
        .of(saved: key != nil, verified: verified, inUse: account == "DASHSCOPE_API_KEY" && state.usesQwenLive && (state.live || state.typedLive))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider).foregroundStyle(P.ink)
                    if let key { Text(Self.masked(key)).font(T.caption).foregroundStyle(P.ink2) }
                }
                Spacer(minLength: 12)
                Text(checking ? "Checking…" : standing.rawValue)
                    .foregroundStyle(standing == .verified || standing == .connected ? P.landed : P.ink2)
                actions
            }
            if editing { field }
            if let note { Text(note).font(T.caption).foregroundStyle(P.ink2) }
        }
        .pageRow()
        .onAppear { key = state.keyGlimpse(account) }
    }

    @ViewBuilder private var actions: some View {
        if editing {
            Button("Cancel", action: cancel)
        } else if key == nil {
            Button("Add key", action: edit).accessibilityLabel("Add \(provider) key")
        } else {
            Menu {
                Button("Test connection", action: test).disabled(checking)
                Button("Replace…", action: edit)
                Divider()
                Button("Remove", role: .destructive, action: remove).disabled(key?.isOwn != true)
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.button).buttonStyle(GlyphButton()).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(provider) key actions")
        }
    }

    private var field: some View {
        SecureField("Paste API key, then press Enter", text: $draft.value)
            .textFieldStyle(.roundedBorder).focused($focused).disabled(checking)
            .onSubmit(save).accessibilityLabel("\(provider) API key")
    }

    static func masked(_ key: KeychainStore.Glimpse) -> String {
        "••••••••\(key.tail)" + (key.isOwn ? "" : " · from ~/.pi")
    }

    private func edit() {
        (note, editing, focused) = (nil, true, true)
    }

    private func cancel() {
        (note, uncheckedKey, checking, editing) = (nil, nil, false, false)
        draft = KeychainDraft()
    }

    private func ask(_ value: String) async -> KeyCheck.Verdict {
        let base = KeyCheck.vendor(provider: provider).flatMap { state.brainBaseURL(vendor: $0) }
        let cleartext = ProcessInfo.processInfo.environment["RAFI_ALLOW_CLEARTEXT_BASE_URL"] == "1"
        return await KeyCheck.check(provider: provider, key: value, baseURL: base, allowCleartext: cleartext,
                                    send: { await OnboardingView.send($0) })
    }

    private func test() {
        guard !checking, let value = KeychainStore.read(account: account) else { return }
        (checking, note) = (true, nil)
        Task { @MainActor in
            let verdict = await ask(value)
            checking = false
            verified = verdict == .valid || verdict == .limited
            note = verdict == .valid ? nil : verdict.testMessage
        }
    }

    private func save() {
        let value = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !checking else { return }
        if uncheckedKey == value { return store(value, verified: false) }
        (checking, note) = (true, nil)
        Task { @MainActor in
            let verdict = await ask(value)
            guard checking else { return }  // cancelled meanwhile: save nothing
            checking = false
            if verdict.saves { return store(value, verified: verdict != .notVerified) }
            uncheckedKey = verdict == .unreachable ? value : nil
            note = verdict == .unreachable ? "Could not check the key. Press Enter again to save it anyway." : verdict.message
        }
    }

    private func store(_ value: String, verified ok: Bool) {
        guard KeychainStore.save(value, account: account) else {
            note = "The key could not be saved. Try again."
            return
        }
        cancel()
        verified = ok
        state.keySaved(account: account)
        key = state.keyGlimpse(account)
    }

    private func remove() {
        guard KeychainStore.delete(account: account) else {
            note = "The key could not be removed. Try again."
            return
        }
        (verified, note) = (false, nil)
        state.keyRemoved(account: account)
        key = state.keyGlimpse(account)
    }
}
