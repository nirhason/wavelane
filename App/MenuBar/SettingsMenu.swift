import AppKit
import AudioEngine
import SwiftUI

/// What the gear in the panel shows, and a right click on the menu-bar icon:
/// the way to the settings window, and what one changes often.
struct SettingsMenu: View {
    let model: MixerModel
    var onShowSettings: () -> Void = {}
    var onShowRouting: () -> Void = {}
    var onSaveProfile: () -> Void = {}

    private var snapshot: EngineSnapshot { model.snapshot }

    var body: some View {
        if let updates = model.updates, let version = updates.waiting {
            Button("Update to \(version.name)…") { updates.check() }
            Divider()
        }
        Button("Settings…", action: onShowSettings)
            .keyboardShortcut(",")
        Button("Routing…", action: onShowRouting)
        profiles
        Divider()
        Button("Quit \(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Wavelane")") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }

    /// Named sets of what every app sounds like.
    private var profiles: some View {
        Menu("Profiles") {
            ForEach(snapshot.profiles, id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { snapshot.activeProfile == name },
                    set: { _ in model.send(.applyProfile(name)) }
                ))
            }
            if !snapshot.profiles.isEmpty { Divider() }
            Button("Save Current as Profile…", action: onSaveProfile)
                .disabled(snapshot.profiles.count >= Config.profileLimit)
            if !snapshot.profiles.isEmpty {
                Menu("Delete Profile") {
                    ForEach(snapshot.profiles, id: \.self) { name in
                        Button(name) { model.send(.deleteProfile(name)) }
                    }
                }
            }
        }
    }
}
