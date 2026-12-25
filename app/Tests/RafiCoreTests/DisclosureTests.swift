import Foundation
import Testing
@testable import RafiCore

@Suite struct DisclosureTests {
    @Test func firstRunTextNamesTheProvider() {
        #expect(Disclosure.firstRun(recipients: ["OpenAI"])
            == "Rafi sends your screen, your voice and the text of the app you are using to OpenAI, while it is running.")
        #expect(Disclosure.firstRun(recipients: ["OpenRouter", "Google", "OpenAI"])
            == "Rafi sends your screen, your voice and the text of the app you are using to OpenRouter, Google and OpenAI, while it is running.")
        #expect(Disclosure.firstRun(recipients: []).contains("on this Mac only"))
    }

    @Test func voiceThatStaysOnTheMacIsNotListedAsSent() {
        #expect(Disclosure.firstRun(recipients: ["OpenAI"], voiceLocal: true)
            == "Rafi sends your screen and the text of the app you are using to OpenAI, while it is running. Your voice stays on this Mac.")
        #expect(Disclosure.indicator(recipients: ["OpenAI"], voiceLocal: true)
            == "Sending your screen and app text to OpenAI; your voice stays on this Mac")
        #expect(!Disclosure.indicator(recipients: ["OpenAI"], voiceLocal: true).contains("voice and"))
    }

    @Test func localVoiceAndMemoryBothShow() {
        let both = Disclosure.firstRun(recipients: ["OpenAI"], voiceLocal: true, memoryOn: true)
        #expect(both == "Rafi sends your screen and the text of the app you are using to OpenAI, while it is running. Your voice stays on this Mac. "
            + Disclosure.memorySent)
        #expect(!both.contains("your voice and"))
    }

    @Test func firstRunMentionsMemoryOnlyWhenOn() {
        let off = Disclosure.firstRun(recipients: ["OpenAI"], memoryOn: false)
        let on = Disclosure.firstRun(recipients: ["OpenAI"], memoryOn: true)
        #expect(off == Disclosure.firstRun(recipients: ["OpenAI"]))  // unchanged when off
        #expect(!off.contains("Memory"))
        #expect(on == off + " " + Disclosure.memorySent)
        #expect(on.contains("recent tasks and stated preferences") && on.contains("~/.rafi"))
        // A model on this Mac: memory stays there too.
        let local = Disclosure.firstRun(recipients: [], memoryOn: true)
        #expect(local.hasSuffix(Disclosure.memoryLocal))
        #expect(local.contains("stay on this Mac"))
    }

    @Test func recipientsAreEveryCompanyThatGetsData() {
        #expect(Disclosure.recipients(provider: "Alibaba DashScope") == ["Alibaba Cloud"])
        #expect(Disclosure.recipients(provider: "Gemini") == ["Google"])
        // Local and Demo models keep frames on the Mac.
        #expect(Disclosure.recipients(provider: "Local").isEmpty)
        #expect(Disclosure.recipients(provider: "Demo").isEmpty)
        #expect(Disclosure.list(["A", "B"]) == "A and B")
    }

    /// One company per engine; another engine's company asks again and is named.
    @Test func anotherEngineAsksAgainAndNamesItsCompany() {
        let qwen = Disclosure.recipients(provider: "Alibaba DashScope"), gemini = Disclosure.recipients(provider: "Gemini")
        #expect(qwen == ["Alibaba Cloud"] && gemini == ["Google"])
        var consent = Disclosure.Consent()
        #expect(!consent.covers(qwen))  // first run: always asks
        consent.accept(qwen)
        #expect(consent.covers(qwen) && !consent.covers(gemini) && consent.unaccepted(gemini) == ["Google"])
        #expect(Disclosure.newRecipientsLine(consent.unaccepted(gemini)) == "New since you last agreed: Google.")
        #expect(Disclosure.newRecipientsLine([]) == nil)
        // Gemma sends nothing, but the first run still asks once.
        var local = Disclosure.Consent()
        #expect(Disclosure.recipients(provider: "Local").isEmpty && !local.covers([]))
        local.accept([])
        #expect(local.covers([]) && !local.covers(qwen))
    }

    /// Switching to a new company asks; switching back to one already
    /// accepted does not.
    @Test func switchingBackToAnAcceptedCompanyDoesNotAsk() {
        var consent = Disclosure.Consent()
        let gemini = Disclosure.recipients(provider: "Gemini")
        let qwen = Disclosure.recipients(provider: "Alibaba DashScope")
        consent.accept(gemini)
        #expect(!consent.covers(qwen) && consent.unaccepted(qwen) == ["Alibaba Cloud"])
        consent.accept(qwen)
        #expect(consent.covers(gemini))  // back to Gemini: no new disclosure
        #expect(consent.covers(qwen))
        #expect(consent.stored == ["Alibaba Cloud", "Google"])
    }

    /// The Local model stays "on this Mac" only when Ollama listens on a
    /// loopback address; any other host is named.
    @Test func nonLoopbackOllamaIsNotThisMac() {
        #expect(Disclosure.recipients(provider: "Local").isEmpty)
        for url in ["http://localhost:11434/v1", "http://127.0.0.1:11434/v1", "http://[::1]:11434/v1"] {
            #expect(Disclosure.recipients(provider: "Local", localBaseURL: url).isEmpty)
        }
        let remote = Disclosure.recipients(provider: "Local",
                                           localBaseURL: "https://gpu-box.example.net/v1")
        #expect(remote == ["the Ollama server at gpu-box.example.net"])
        #expect(Disclosure.firstRun(recipients: remote).contains("to the Ollama server at gpu-box.example.net,"))
        #expect(!Disclosure.firstRun(recipients: remote).contains("this Mac"))
        #expect(Disclosure.recipients(provider: "Local",
                                      localBaseURL: "http://192.168.1.20:11434/v1") == ["the Ollama server at 192.168.1.20"])
        #expect(!Disclosure.isLoopback(host: "127.example.com") && Disclosure.isLoopback(host: "127.0.0.2"))
        // A remote Ollama is a new recipient: accepting "this Mac" does not cover it.
        var consent = Disclosure.Consent()
        consent.accept([])
        #expect(!consent.covers(remote))
        // Where the brain reads it: the variable first, then the config file.
        let toml = "provider = \"ollama:x\"\n[base_urls]\nollama = \"http://gpu-box.example.net:11434/v1\" # remote\n"
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: toml) == "http://gpu-box.example.net:11434/v1")
        #expect(Disclosure.ollamaBaseURL(env: ["RAFI_OLLAMA_BASE_URL": "http://10.0.0.5/v1"], configText: toml)
            == "http://10.0.0.5/v1")
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: "base_urls.ollama = 'http://h/v1'\n") == "http://h/v1")
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: "[base_urls]\nopenai = \"x\"\n") == nil)
        #expect(Disclosure.ollamaBaseURL(env: [:], configText: nil) == nil)
    }

    /// Stored as the accepted set; an install that accepted the old plain
    /// flag counts as accepted for the current recipients (Live off).
    @Test func consentLoadsTheSetOrMigratesTheOldFlag() {
        #expect(Disclosure.Consent.load(stored: ["OpenAI"], legacyAccepted: true, legacyRecipients: { ["X"] }).stored == ["OpenAI"])
        let migrated = Disclosure.Consent.load(stored: nil, legacyAccepted: true, legacyRecipients: { ["OpenAI"] })
        #expect(migrated.covers(["OpenAI"]))
        #expect(!migrated.covers(["OpenAI", "Google"]))  // Live on still asks
        #expect(Disclosure.Consent.load(stored: nil, legacyAccepted: false, legacyRecipients: { ["OpenAI"] }).accepted == nil)
        #expect(Disclosure.Consent.load(stored: [], legacyAccepted: false, legacyRecipients: { [] }).covers([]))
    }

    /// Idle: frames stay with the brain on this Mac until you ask.
    @Test func idleIndicatorSaysSharedWhenYouAsk() {
        #expect(Disclosure.menuBarTitle(recipients: ["OpenAI"], active: false)
            == "Shared with OpenAI when you ask")
        #expect(Disclosure.indicator(recipients: ["OpenAI"], active: false)
            .hasPrefix("Shared with OpenAI when you ask"))
        #expect(!Disclosure.indicator(recipients: ["OpenAI"], active: false).contains("Sending"))
        #expect(Disclosure.menuBarTitle(recipients: []) == "Stays on this Mac")
    }

    @Test func indicatorSaysWhatAndToWhom() {
        #expect(Disclosure.indicator(recipients: ["OpenAI"])
            == "Sending your screen, voice and app text to OpenAI")
        #expect(Disclosure.indicator(recipients: []) == "Your screen, voice and app text stay on this Mac")
        #expect(Disclosure.menuBarTitle(recipients: ["OpenAI", "Google"]) == "Screen → OpenAI, Google")
    }

    @Test func sessionCreateCarriesCaptureAndConfirmations() throws {
        let d = DisplayInfo(id: 1, widthPt: 100, heightPt: 100, scale: 2, originX: 0, originY: 0)
        let screen = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SessionCreate(displays: [d], mode: .background, inputBackend: "ax+pid"))) as? [String: Any]
        #expect(screen?["capture"] as? String == "screen")
        #expect(screen?["confirmations"] == nil)  // default on: not sent
        let priv = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            SessionCreate(displays: [d], mode: .background, inputBackend: "ax+pid", targetApp: "FixtureApp",
                          capture: .app, confirmations: false))) as? [String: Any]
        #expect(priv?["capture"] as? String == "app")
        #expect(priv?["confirmations"] as? Bool == false)
    }

    /// The planner, safety check and speech-to-text a connected
    /// brain reports are named, so a brain started by hand with another
    /// company's key in its shell never sends there under "Stays on this Mac".
    @Test func whatTheConnectedBrainReportsIsNamed() {
        func r(_ specs: [String], baseURL: @escaping (String) -> String? = { _ in nil }) -> [String] {
            Disclosure.recipients(provider: "Local", brainSpecs: specs, baseURL: baseURL)
        }
        #expect(r(["ollama:gemma4", "local"]).isEmpty)
        #expect(r(["ollama:gemma4", "heuristic"]).isEmpty)
        #expect(r(["dashscope:qwen3.8-omni-flash", "gemini-decision"]) == ["Alibaba Cloud", "Google"])
        #expect(r(["structured:gemini:gemini-3.5-flash-lite"]) == ["Google"])
        #expect(r(["jev"]) == ["TypeSafe"])
        #expect(r(["openai:gpt-6-luna"]) == ["openai"])  // unknown here: named by its id, never left out
        #expect(r(["nemotron"]).isEmpty)  // its default address is this Mac
        #expect(r(["nemotron"], baseURL: { _ in "http://127.0.0.1:8000/v1" }).isEmpty)
        #expect(r(["nemotron"], baseURL: { _ in "http://gpu-box.lan:8000/v1" }) == ["the Nemotron server at gpu-box.lan"])
        // The same names as the app's own settings, so a brain the app started asks nothing new.
        #expect(Disclosure.recipients(provider: "Gemini", brainSpecs: ["gemini:gemini-3.5-flash-lite", "local"]) == ["Google"])
        #expect(Disclosure.recipients(provider: "Local", localBaseURL: "http://gpu-box.lan:11434",
                                      brainSpecs: ["ollama:gemma4"], baseURL: { _ in "http://gpu-box.lan:11434" })
            == ["the Ollama server at gpu-box.lan"])
    }

    @Test func geminiDeciderNamesGoogle() {
        // A Gemini Decision safety check gets the action, the task and the newest frame.
        let both = Disclosure.recipients(provider: "Alibaba DashScope", decider: "gemini-decision:gemini-decision-2")
        #expect(both == ["Alibaba Cloud", "Google"])
        #expect(Disclosure.recipients(provider: "Gemini", decider: "gemini-decision") == ["Google"])
        #expect(Disclosure.deciderCompany("structured:gemini:gemini-3.5-flash-lite") == "Google")
        #expect(Disclosure.deciderCompany("gemini:gemini-decision-2") == "Google")
        #expect(Disclosure.deciderCompany("jev") == "TypeSafe")
        for spec in ["local", "nemotron", "fake", "", "  "] { #expect(Disclosure.deciderCompany(spec) == nil) }
        // Who accepted Alibaba only is asked again before a Gemini decider gets anything.
        #expect(!Disclosure.Consent(accepted: ["Alibaba Cloud"]).covers(both))
    }

    @Test func deciderSpecComesFromTheEnvironmentThenTheConfigFile() {
        let toml = """
            provider = "gemini:gemini-3.5-flash-lite"
            decider = "gemini-decision:gemini-decision-2"  # safety check
            [base_urls]
            decider = "x"
            """
        #expect(Disclosure.deciderSpec(env: [:], configText: toml) == "gemini-decision:gemini-decision-2")
        #expect(Disclosure.deciderSpec(env: ["RAFI_DECIDER": "local"], configText: toml) == "local")
        #expect(Disclosure.deciderSpec(env: [:], configText: "[base_urls]\ndecider = \"x\"\n") == nil)
        #expect(Disclosure.deciderSpec(env: [:], configText: nil) == nil)
        // Base URLs read the same way as before.
        #expect(Disclosure.baseURL(vendor: "ollama", env: [:], configText: "[base_urls]\nollama = \"http://gpu:11434/v1\"\n")
            == "http://gpu:11434/v1")
        #expect(Disclosure.baseURL(vendor: "ollama", env: [:], configText: "base_urls.ollama = \"http://a/v1\"\n")
            == "http://a/v1")
    }
}
