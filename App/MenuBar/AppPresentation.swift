import AudioEngine

/// The engine's rows as the panel shows them. The engine knows an app by its
/// sound; the panel also knows which apps are open, and what an app is called
/// that has never made a sound here. Pure.
enum AppPresentation {
    /// - running: the bundle identifiers of the apps that are open now.
    /// - name: an installed app's name, by bundle identifier.
    static func rows(_ apps: [AppState], running: Set<String>, name: (String) -> String?) -> [AppState] {
        apps.map { app in
            var app = app
            // An app added from the list has no name yet but its identifier.
            if app.name == app.id, let known = name(app.id) { app.name = known }
            // Open and silent is not the same as closed.
            if running.contains(app.id) { app.isPresent = true }
            return app
        }
        .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }
}
