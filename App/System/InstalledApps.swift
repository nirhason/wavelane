import AppKit

/// An app on this Mac, running or not.
struct InstalledApp: Identifiable, Equatable, Sendable {
    /// Its bundle identifier.
    let id: String
    let name: String
    let url: URL
}

/// The apps on this Mac, for "Add Application".
enum InstalledApps {
    static var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            // Where macOS keeps Safari; /Applications only points at it.
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
        ]
    }

    /// Looks in the folders and one level down ("Utilities", a maker's own
    /// folder). Of two copies of an app, the one found first is listed.
    static func scan(_ folders: [URL], excluding own: String? = Bundle.main.bundleIdentifier) -> [InstalledApp] {
        var found: [String: InstalledApp] = [:]
        for folder in folders {
            for url in contents(of: folder) {
                let bundles = url.pathExtension == "app" ? [url] : contents(of: url).filter { $0.pathExtension == "app" }
                for bundle in bundles {
                    guard let app = read(bundle), app.id != own, found[app.id] == nil else { continue }
                    found[app.id] = app
                }
            }
        }
        return found.values.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    static func matching(_ text: String, in apps: [InstalledApp]) -> [InstalledApp] {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return apps }
        return apps.filter { $0.name.localizedStandardContains(wanted) }
    }

    /// The name the Finder shows for an app.
    static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
    }

    private static func read(_ url: URL) -> InstalledApp? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty,
              // A background service has no sound anyone would look for.
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool != true else { return nil }
        return InstalledApp(id: id, name: name(of: url), url: url)
    }
}
