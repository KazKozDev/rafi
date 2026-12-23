import RafiCore

/// The line at the bottom of Settings: can Rafi work, and if not, which page fixes it.
struct SettingsStatus: Equatable {
    enum Level { case ready, busy, attention }
    let title: String
    let detail: String
    let level: Level
    let pane: SettingsView.Pane

    /// The first thing in the way wins: a key, then what macOS must allow, then the server.
    static func of(_ connection: ConnectionStatus, keyMissing: Bool, permissions: InputReadiness.Permissions,
                   needsMicrophone: Bool, model: String) -> SettingsStatus {
        if keyMissing { return setup("API key missing", .intelligence) }
        if !permissions.screenRecordingWorks { return setup("Screen Recording access missing", .privacy) }
        if !permissions.accessibility { return setup("Accessibility access missing", .privacy) }
        if needsMicrophone, permissions.microphone != .allowed { return setup("Microphone access missing", .privacy) }
        switch connection {
        case .connected: return SettingsStatus(title: "Rafi is ready", detail: model, level: .ready, pane: .intelligence)
        case .connecting: return SettingsStatus(title: "Connecting", detail: model, level: .busy, pane: .advanced)
        case .off, .unreachable: return SettingsStatus(title: "Server offline", detail: "Reconnect", level: .attention, pane: .advanced)
        }
    }

    private static func setup(_ what: String, _ pane: SettingsView.Pane) -> SettingsStatus {
        SettingsStatus(title: "Setup required", detail: what, level: .attention, pane: pane)
    }
}

extension ConnectionStatus {
    var word: String {
        switch self {
        case .off: return "Off"
        case .connecting: return "Connecting"
        case .connected: return "Connected"
        case .unreachable: return "Offline"
        }
    }
}

extension AppState {
    func settingsStatus(_ permissions: InputReadiness.Permissions) -> SettingsStatus {
        let accounts = [BrainLaunch.provider(named: provider).keyAccount, usesQwenLive ? "DASHSCOPE_API_KEY" : nil].compactMap { $0 }
        return .of(status, keyMissing: accounts.contains { !keyIsSaved($0) }, permissions: permissions,
                   needsMicrophone: listensForName, model: modelProfile.liveTitle)
    }
}
