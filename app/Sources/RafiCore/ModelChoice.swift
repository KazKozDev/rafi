import Foundation

/// Which engine a fresh install starts on. The user's own choice always wins.
public enum ModelChoice {
    public static let defaultProvider = BrainLaunch.providers[0].name

    /// The first engine whose key is already saved, else the default one,
    /// which then asks for its key. Gemma is never picked unasked: it needs
    /// Ollama and a download.
    public static func firstWorking(keySaved: (String) -> Bool) -> String {
        BrainLaunch.providers.first { $0.keyAccount.map(keySaved) ?? false }?.name ?? defaultProvider
    }

    /// Saving a key selects its engine when the app itself had picked one
    /// that has no key. The user's own choice is kept.
    public static func providerAfterSavingKey(current name: String, account: String, pickedForMe: Bool,
                                              keySaved: (String) -> Bool) -> String? {
        guard pickedForMe, let missing = BrainLaunch.provider(named: name).keyAccount, !keySaved(missing) else { return nil }
        return BrainLaunch.providers.first { $0.keyAccount == account }?.name
    }
}
