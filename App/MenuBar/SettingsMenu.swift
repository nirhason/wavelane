import AppKit
import AudioEngine
import SwiftUI

/// What the gear in the panel shows, and a right click on the menu-bar icon.
struct SettingsMenu: View {
    let model: MixerModel
    /// Nil where the app cannot be a login item (sample data, pictures).
    var loginItem: LoginItem?
    var onShowPermissions: () -> Void = {}
    var onSaveProfile: () -> Void = {}

    private var snapshot: EngineSnapshot { model.snapshot }

    var body: some View {
        profiles
        preferredOutputs
        volumeKeys
        Button("Permissions…", action: onShowPermissions)
        if let loginItem {
            Toggle("Open at Login", isOn: Binding(
                get: { loginItem.isOn },
                set: { loginItem.set($0) }
            ))
        }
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

    /// Whether a choice made from the volume display lasts.
    private var volumeKeys: some View {
        Menu("Volume Keys Control") {
            Picker("Volume Keys Control", selection: Binding(
                get: { model.volumeKeys.staysWithLast },
                set: { model.volumeKeys.staysWithLast = $0 }
            )) {
                Text("Main Output").tag(false)
                Text("Last Used").tag(true)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
    }

    /// The outputs to switch to by themselves when they connect.
    private var preferredOutputs: some View {
        let menu = OutputPriorityMenu(priority: snapshot.outputPriority, devices: snapshot.devices)
        return Menu("Preferred Outputs") {
            Text("Switch to the first one that is connected")
            Divider()
            ForEach(menu.items, id: \.uid) { item in
                Toggle(item.title, isOn: Binding(
                    get: { item.isOn },
                    set: { _ in model.send(.setOutputPriority(menu.toggling(item.uid))) }
                ))
            }
        }
    }
}
