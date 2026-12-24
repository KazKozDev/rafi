import RafiClient
import RafiCore
import SwiftUI

/// One provider's key, a row like any other: a field that shows its last
/// characters and takes a new one, and a menu to test or remove it.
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
    @ViewState private var checking = false
    @ViewState private var verified = false
    @ViewState private var note: String?
    /// The company could not be asked about it: Enter again saves it.
    @ViewState private var uncheckedKey: String?

    private var standing: Standing {
        .of(saved: key != nil, verified: verified, inUse: account == state.engine.keyAccount && (state.live || state.typedLive))
    }

    private var caption: String? {
        if checking { return "Checking…" }
        if let note { return note }
        if draft.canSave { return "Press Enter to save." }
        return standing == .verified || standing == .connected ? standing.rawValue : nil  // the dots already say saved
    }

    var body: some View {
        PageRow("\(provider) key", status: caption) {
            HStack(spacing: PageLook.besideGap) {
                SecureField("", text: $draft.value, prompt: Text(key.map(Self.masked) ?? "Paste API key"))
                    .rowField(width: key == nil ? PageLook.controlWidth : PageLook.besideButtonWidth).disabled(checking)
                    .onSubmit(save).onExitCommand(perform: cancel).accessibilityLabel("\(provider) API key")
                if key != nil { actions }
            }
        }
        .onAppear { key = state.keyGlimpse(account) }
    }

    private var actions: some View {
        Menu {
            Button("Test connection", action: test).disabled(checking)
            Divider()
            Button("Remove", role: .destructive, action: remove).disabled(key?.isOwn != true)
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(GlyphButton()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(provider) key actions")
    }

    static func masked(_ key: KeychainStore.Glimpse) -> String {
        "••••••••\(key.tail)" + (key.isOwn ? "" : " · from ~/.pi")
    }

    private func cancel() {
        (note, uncheckedKey, checking) = (nil, nil, false)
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
