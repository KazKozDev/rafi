import Foundation
import RafiCore

/// Exact names published by the application, including those for locales
/// other than the current user's. No substring or frontmost-app fallback.
enum ApplicationNames {
    /// How a name matched a bundle. `identity`: its filename, bundle
    /// identifier, or a name in its own Info.plist. `localized`: only a
    /// translated name from one of its InfoPlist.strings.
    enum Match: Equatable { case identity, localized }

    static func match(_ query: String, url: URL) -> Match? {
        func equal(_ candidate: String?) -> Bool {
            candidate?.caseInsensitiveCompare(query) == .orderedSame
        }
        if equal(url.lastPathComponent) || equal(url.deletingPathExtension().lastPathComponent) { return .identity }
        guard let bundle = Bundle(url: url) else { return nil }
        if equal(bundle.bundleIdentifier) { return .identity }
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        if keys.contains(where: { equal(bundle.infoDictionary?[$0] as? String) }) { return .identity }
        for key in keys {
            for tag in bundle.localizations {
                let value: String?
                if #available(macOS 15.4, *), tag != "Base" {
                    value = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist",
                                                   localizations: [Locale.Language(identifier: tag)])
                } else {
                    value = bundle.url(forResource: tag, withExtension: "lproj")
                        .flatMap { Bundle(url: $0) }?.localizedString(forKey: key, value: nil, table: "InfoPlist")
                }
                if value != key, equal(value) { return .localized }
            }
        }
        return nil
    }

    static func matches(_ query: String, url: URL) -> Bool { match(query, url: url) != nil }

    // Speech recognition can return a brand without its release channel.
    // Match only known identifiers, and only if there is a single installation.
    private static let braveIDs: Set<String> = ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]
    private static let spokenNames: [String: Set<String>] = [
        "сафари": ["com.apple.Safari"],
        "brave": braveIDs,
        "брейв": braveIDs,
    ]

    /// The apps in `directories` and one folder below them: Adobe and others
    /// install into a folder of their own.
    private static func apps(in directories: [String]) -> [URL] {
        func list(_ url: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        }
        func isApp(_ url: URL) -> Bool { url.pathExtension.lowercased() == "app" }
        let roots = Set(directories)  // Utilities is one of them and inside another
        return directories.flatMap { list(URL(fileURLWithPath: $0)) }.flatMap { url -> [URL] in
            if isApp(url) { return [url] }
            return roots.contains(url.path) ? [] : list(url).filter(isApp)
        }
    }

    /// The names `open` takes, for a model that asked for one that is not there.
    static func all(directories: [String] = OpenTarget.appDirectories(
        home: FileManager.default.homeDirectoryForCurrentUser.path
    )) -> [String] {
        Set(apps(in: directories).map { $0.deletingPathExtension().lastPathComponent }).sorted()
    }

    /// Fallback when the ordinary filename and running-app lookups miss.
    /// A localized name never wins over another app's identity: when any
    /// bundle matches by filename, bundle identifier or Info.plist name, only
    /// those count. Two matches at the deciding level resolve to nothing.
    static func installed(_ name: String, directories: [String] = OpenTarget.appDirectories(
        home: FileManager.default.homeDirectoryForCurrentUser.path
    )) -> OpenTarget? {
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains("/"), !query.hasPrefix("~") else { return nil }
        let aliases = spokenNames[query.lowercased()] ?? []
        var identity: [URL] = [], localized: [URL] = [], spoken: [URL] = []
        for url in apps(in: directories) {
            if !aliases.isEmpty, let id = Bundle(url: url)?.bundleIdentifier, aliases.contains(id) {
                spoken.append(url)
            }
            switch match(query, url: url) {
            case .identity?: identity.append(url)
            case .localized?: localized.append(url)
            case nil: break
            }
        }
        let hits = !identity.isEmpty ? identity : (!localized.isEmpty ? localized : spoken)
        guard hits.count == 1, let url = hits.first else { return nil }
        return .app(path: url.path)
    }
}
