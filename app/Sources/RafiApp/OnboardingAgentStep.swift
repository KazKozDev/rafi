import RafiClient
import RafiCore
import SwiftUI

/// Where a pasted key is: not checked yet, being checked, or the answer.
enum KeyCheckPhase: Equatable {
    case idle, checking
    case done(KeyCheck.Verdict)
}

/// Step 1, Agent: one of the three engines, then its key (checked before it is
/// saved) or, for Gemma, what to install.
extension OnboardingView {
    var chosen: BrainLaunch.Provider { state.engine }
    var hasKey: Bool { chosen.keyAccount.map { state.keyIsSaved($0) } ?? true }

    /// Who receives data, from the same rule as the disclosure.
    var dataLine: String {
        let goes = Disclosure.recipients(provider: state.provider, localBaseURL: state.localBaseURL)
        return goes.isEmpty ? "Data stays on this Mac" : "Data goes to \(Disclosure.list(goes))"
    }

    func pick(_ name: String) {
        let before = state.provider
        state.chooseModel(name)  // restarts a running brain (Run onboarding again)
        if state.provider != before {
            keyDraft = KeychainDraft()
            keyCheck = .idle
        }
    }

    static let firstLookHint = "A dry run with no model, no key and no permission: Rafi turns the words into a "
        + "scroll and shows it. Nothing moves, nothing is captured and nothing leaves this Mac."

    /// What the first look did, in one line; nil before it ran.
    var firstLookLine: String? {
        switch state.firstLookState {
        case .idle: return nil
        case .running: return state.brainNote ?? "Starting Rafi on this Mac"
        case .done:
            let time = state.firstLookMS.map { " in \($0) ms" } ?? ""
            return "Done\(time): \u{201C}\(AppState.instantDemoText)\u{201D} became a scroll, with no model. Dry run, nothing moved."
        case .failed(let why): return why
        }
    }

    /// "See it work first", before any choice: the instant dry run (OnboardingFlow.firstLookAllowed).
    @ViewBuilder var firstLookSection: some View {
        if state.firstLookAvailable || state.firstLookState != .idle {
            HStack(spacing: 10) {
                Button(state.firstLookState == .idle ? "See it work first: try \u{201C}\(AppState.instantDemoText)\u{201D}"
                                                     : "Try \u{201C}\(AppState.instantDemoText)\u{201D} again") {
                    state.runFirstLook()
                }
                .buttonStyle(LinkButton(strong: true))
                .disabled(state.firstLook || !state.firstLookAvailable)
                .obControl("See it work first: try \(AppState.instantDemoText)", hint: Self.firstLookHint)
                if let line = firstLookLine {
                    Text(line).font(T.body).foregroundStyle(OB.ink2).lineLimit(2)
                        .obLabel(line)
                }
            }
        }
    }

    @ViewBuilder var agentStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            firstLookSection
            VStack(spacing: 0) { ForEach(BrainLaunch.providers, id: \.name, content: engineRow) }.pageCard()
            VStack(alignment: .leading, spacing: 10) {
                if chosen.keyAccount == nil {
                    Text(chosen.keyHint).font(T.body).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                } else {
                    keyRow
                }
                Text(dataLine).font(T.body).foregroundStyle(OB.ink)
            }
            .padding(PageLook.rowPadding)
            .pageCard()
        }
    }

    func engineRow(_ engine: BrainLaunch.Provider) -> some View {
        PageRow(engine.title, note: engine.about) {
            if engine.name == state.provider {
                Label("Selected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(OB.accentText).labelStyle(.titleAndIcon)
                    .obLabel("\(engine.title): selected")
            } else {
                Button("Use") { pick(engine.name) }
                    .buttonStyle(SecondaryButton())
                    .obControl("Use \(engine.title)", hint: engine.about)
            }
        }
    }

    @ViewBuilder var keyRow: some View {
        if let account = chosen.keyAccount {
            HStack(spacing: 10) {
                if hasKey && !keyDraft.replacing {
                    OBStatusTag(on: true, onText: keyCheck == .done(.notVerified) ? "Key saved, not verified" : "Key saved")
                    Button("Replace") { keyDraft.beginReplacement(); keyCheck = .idle }.buttonStyle(LinkButton(strong: true))
                        .obControl("Replace key", hint: "Paste a new \(chosen.name) key")
                } else {
                    Group {
                        if isStatic {
                            OBFieldLook(text: "Paste your \(chosen.name) key", placeholder: true)
                        } else {
                            SecureField("Paste your \(chosen.name) key", text: $keyDraft.value)
                                .textFieldStyle(.roundedBorder).font(T.body)
                                .onSubmit(checkAndSaveKey)
                        }
                    }
                    .obControl("\(chosen.name) API key", hint: "Checked with \(chosen.name), then saved on this Mac, never to a file. Return does this.")
                    Button(keyCheck == .checking ? "Checking" : "Check and save", action: checkAndSaveKey)
                        .buttonStyle(SecondaryButton())
                        .disabled(!keyDraft.canSave || keyCheck == .checking)
                        .obControl("Check and save key", hint: "Asks \(chosen.name) whether the key works (a free request, no screenshot), then saves it on this Mac")
                }
            }
            if case .done(let verdict) = keyCheck {
                HStack(spacing: 10) {
                    Label(verdict.message, systemImage: verdict.saves ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(T.body).foregroundStyle(verdict.saves ? OB.ok : OB.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .obLabel(verdict.message)
                    if (verdict == .unreachable || verdict == .refused) && keyDraft.canSave {
                        Button("Save without checking") {
                            saveKey()
                            if hasKey { keyCheck = .done(.notVerified) }
                        }
                        .buttonStyle(LinkButton(strong: true))
                            .obControl("Save without checking", hint: "Saves the key on this Mac without asking \(chosen.name)")
                    }
                }
            }
            if keyDraft.saveFailed {
                Label("Could not save the key. Try again.", systemImage: "exclamationmark.triangle.fill")
                    .font(T.body).foregroundStyle(OB.ink)
            }
            Text("Get one at \(chosen.keyHint). Kept as \(account) on this Mac.")
                .font(T.body).foregroundStyle(OB.ink2)
        }
    }

    /// Asks the provider whether the key works (one free request, no
    /// screenshot), then saves it. A refused key is not saved; with no answer
    /// the user may save it anyway.
    func checkAndSaveKey() {
        guard chosen.keyAccount != nil, keyDraft.canSave, keyCheck != .checking else { return }
        let provider = chosen.name, key = keyDraft.value
        keyCheck = .checking
        Task { @MainActor in
            // Where the brain will send this key: a custom base URL (a gateway) when one is set.
            let base = KeyCheck.vendor(provider: provider).flatMap { state.brainBaseURL(vendor: $0) }
            let cleartext = ProcessInfo.processInfo.environment["RAFI_ALLOW_CLEARTEXT_BASE_URL"] == "1"
            let verdict = await KeyCheck.check(provider: provider, key: key, baseURL: base, allowCleartext: cleartext,
                                               send: Self.send)
            guard state.provider == provider, keyDraft.value == key else { return }  // changed meanwhile
            keyCheck = .done(verdict)
            if verdict.saves { saveKey() }
        }
    }

    func saveKey() {
        guard let account = chosen.keyAccount else { return }
        if keyDraft.save(using: { KeychainStore.save($0, account: account) }) {
            state.keySaved(account: account)
        }
    }

    /// The key check's network: an ephemeral session (no cookies, no cache).
    static func send(_ request: URLRequest) async -> Int? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }
}
