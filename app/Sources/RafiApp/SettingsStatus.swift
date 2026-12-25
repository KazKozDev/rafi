import RafiCore

/// The line at the bottom of Settings: can Rafi work, and if not, which page fixes it.
struct SettingsStatus: Equatable {
    enum Level { case ready, busy, attention }
    let title: String
    /// What to do about it; nil when there is nothing to do.
    var detail: String?
    let level: Level
    let pane: SettingsView.Pane
    /// Pressing the line also tries the server again.
    var reconnects = false

    /// The first thing in the way wins: a key, then what macOS must allow, then the server.
    static func of(_ connection: ConnectionStatus, keyMissing: Bool, permissions: InputReadiness.Permissions,
                   needsMicrophone: Bool) -> SettingsStatus {
        if keyMissing { return setup("API key missing", .intelligence) }
        if !permissions.screenRecordingWorks { return setup("Screen Recording access missing", .privacy) }
        if !permissions.accessibility { return setup("Accessibility access missing", .privacy) }
        if needsMicrophone, permissions.microphone != .allowed { return setup("Microphone access missing", .privacy) }
        switch connection {
        case .connected: return SettingsStatus(title: "Rafi is ready", level: .ready, pane: .intelligence)
        case .connecting: return SettingsStatus(title: "Connecting", level: .busy, pane: .intelligence)
        case .off, .unreachable: return SettingsStatus(title: "Server offline", detail: "Reconnect", level: .attention, pane: .intelligence, reconnects: true)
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
        return .of(status, keyMissing: engine.keyAccount.map { !keyIsSaved($0) } ?? false, permissions: permissions,
                   needsMicrophone: listensForName)
    }
}
