import Foundation
import Security

public enum KeychainWrite {
    public static func save(update: () -> OSStatus, insert: () -> OSStatus) -> Bool {
        let status = update()
        if status == errSecItemNotFound { return insert() == errSecSuccess }
        return status == errSecSuccess
    }
}

/// Local file-backed API key store (`~/.rafi/keys.json`, chmod 0600) with
/// automatic read fallback to `~/.pi/agent/models.json`. Avoids macOS Keychain
/// ACL prompts after local app rebuilds while keeping keys private on disk.
/// When `RAFI_KEYCHAIN_SERVICE` is set (unit tests), uses Keychain as before.
public enum KeychainStore {
    public static var service = ProcessInfo.processInfo.environment["RAFI_KEYCHAIN_SERVICE"] ?? "ai.rafi.app"
    /// Before the rename keys lived under this service (and in ~/.rafi):
    /// reads fall back to it, saves always write the new store.
    static let legacyService = "ai.rafi.app"

    private static var useSystemKeychain: Bool {
        ProcessInfo.processInfo.environment["RAFI_KEYCHAIN_SERVICE"] != nil
    }

    private static var storeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".rafi", isDirectory: true)
            .appendingPathComponent("keys.json")
    }

    private static var piModelsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pi/agent/models.json")
    }

    private static let piAccountMap: [String: String] = [
        "dashscope": "DASHSCOPE_API_KEY",
        "deepseek": "DEEPSEEK_API_KEY",
        "openrouter": "OPENROUTER_API_KEY",
        "deepinfra": "DEEPINFRA_API_KEY",
        "fireworks": "FIREWORKS_API_KEY",
        "baseten": "BASETEN_API_KEY",
        "openai": "OPENAI_API_KEY",
        "anthropic": "ANTHROPIC_API_KEY",
        "gemini": "GEMINI_API_KEY",
    ]

    private static func readFileDict() -> [String: String] {
        guard let data = try? Data(contentsOf: storeURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return [:] }
        return dict
    }

    private static var legacyStoreURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".rafi", isDirectory: true)
            .appendingPathComponent("keys.json")
    }

    private static func readLegacyFileDict() -> [String: String] {
        guard let data = try? Data(contentsOf: legacyStoreURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return [:] }
        return dict
    }

    private static func writeFileDict(_ dict: [String: String]) -> Bool {
        writeFileDict(dict, to: storeURL)
    }

    private static func writeFileDict(_ dict: [String: String], to url: URL) -> Bool {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    private static func readPiKeys() -> [String: String] {
        guard let data = try? Data(contentsOf: piModelsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [String: Any]
        else { return [:] }
        var out: [String: String] = [:]
        for (piName, account) in piAccountMap {
            guard let entry = providers[piName] as? [String: Any],
                  let raw = entry["apiKey"] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !["ollama", "lm-studio", "none", "local"].contains(trimmed.lowercased()) {
                out[account] = trimmed
            }
        }
        return out
    }

    private static func allLocalKeys() -> [String: String] {
        var merged = readPiKeys()
        for (k, v) in readLegacyFileDict() where !v.isEmpty {
            merged[k] = v
        }
        for (k, v) in readFileDict() where !v.isEmpty {
            merged[k] = v
        }
        return merged
    }

    private static func systemValue(service: String, account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func systemHas(service: String, account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnAttributes as String: true]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    public static func save(_ value: String, account: String) -> Bool {
        if useSystemKeychain {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service, kSecAttrAccount as String: account]
            let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                             kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked]
            return KeychainWrite.save(
                update: { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) },
                insert: { SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) }
            )
        }
        var dict = readFileDict()
        dict[account] = value
        return writeFileDict(dict)
    }

    /// Only for handing the key to the brain process the app starts; never shown in the UI.
    public static func read(account: String) -> String? {
        if useSystemKeychain {
            return systemValue(service: service, account: account)
                ?? systemValue(service: legacyService, account: account)
        }
        return allLocalKeys()[account]
    }

    public static func has(account: String) -> Bool {
        if useSystemKeychain {
            // The legacy-service fallback is the real app's key migration; a
            // test service must stay isolated from the user's old keys.
            return systemHas(service: service, account: account)
                || (service == "ai.rafi.app" && systemHas(service: legacyService, account: account))
        }
        return !(allLocalKeys()[account] ?? "").isEmpty
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        if useSystemKeychain {
            func deleteOne(_ svc: String) -> Bool {
                let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: svc,
                                        kSecAttrAccount as String: account]
                return SecItemDelete(q as CFDictionary) == errSecSuccess
            }
            let ours = deleteOne(service)
            let legacy = deleteOne(legacyService)
            return ours || legacy
        }
        var dict = readFileDict()
        let existed = dict.removeValue(forKey: account) != nil
        // The pre-rename file is a read fallback: deleting must remove the
        // account there too, or the merge in allLocalKeys() resurrects it.
        var legacy = readLegacyFileDict()
        let legacyExisted = legacy.removeValue(forKey: account) != nil
        if legacyExisted { _ = writeFileDict(legacy, to: legacyStoreURL) }
        return existed || legacyExisted ? writeFileDict(dict) : true
    }

    /// The account names saved under this app's service (never the values).
    public static func accounts() -> [String] {
        if useSystemKeychain {
            func names(_ svc: String) -> [String] {
                let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: svc,
                                        kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
                var out: CFTypeRef?
                guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
                      let items = out as? [[String: Any]] else { return [] }
                return items.compactMap { $0[kSecAttrAccount as String] as? String }
            }
            return Array(Set(names(service) + names(legacyService))).sorted()
        }
        return allLocalKeys().keys.sorted()
    }

    /// The keys for `accounts` that are saved, as env var name -> value.
    public static func keys(for accounts: [String], read: (String) -> String? = KeychainStore.read) -> [String: String] {
        var out: [String: String] = [:]
        for a in accounts {
            if let v = read(a), !v.isEmpty { out[a] = v }
        }
        return out
    }
}
