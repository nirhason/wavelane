import AudioEngine
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, outputs, shortcuts, presets, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .outputs: "Outputs"
        case .shortcuts: "Volume Keys"
        case .presets: "Presets"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .outputs: "hifispeaker"
        case .shortcuts: "keyboard"
        case .presets: "slider.vertical.3"
        case .about: "info.circle"
        }
    }
}

@MainActor @Observable
final class SettingsNavigation {
    var page: SettingsPage = .general
}

/// Everything that is set once and left: the panel and its menu keep what is
/// used every day.
struct SettingsView: View {
    static let size = CGSize(width: 660, height: 460)

    let model: MixerModel
    let navigation: SettingsNavigation
    var loginItem: LoginItem?
    var onShowPermissions: () -> Void = {}
    var onSaveProfile: () -> Void = {}
    var onPageChange: () -> Void = {}

    var body: some View {
        NavigationSplitView {
            List(SettingsPage.allCases, selection: Binding(
                get: { navigation.page },
                set: { if let page = $0 { navigation.page = page } }
            )) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(180)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Form {
                switch navigation.page {
                case .general: GeneralPage(model: model, loginItem: loginItem, onShowPermissions: onShowPermissions)
                case .outputs: OutputsPage(model: model)
                case .shortcuts: ShortcutsPage(model: model, onShowPermissions: onShowPermissions)
                case .presets: PresetsPage(model: model, onSaveProfile: onSaveProfile)
                case .about: AboutPage()
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: navigation.page) {
            model.shortcuts.cancelRecording()
            onPageChange()
        }
    }
}

// MARK: General

private struct GeneralPage: View {
    let model: MixerModel
    let loginItem: LoginItem?
    let onShowPermissions: () -> Void

    var body: some View {
        if let loginItem {
            Section {
                Toggle("Open at Login", isOn: Binding(get: { loginItem.isOn }, set: { loginItem.set($0) }))
            }
        }
        if let updates = model.updates { UpdatesSection(updates: updates) }
        Section {
            PermissionLine(title: "Audio access", isGranted: model.snapshot.capturePermission == .granted)
            AccessibilityLine(title: "Volume keys")
            HStack {
                Spacer()
                Button("Permissions…", action: onShowPermissions)
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text("Wavelane needs audio access to change an app's volume, and the second one to answer the keyboard's volume keys.")
                .settingsNote()
        }
    }
}

private struct UpdatesSection: View {
    let updates: Updates

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updates.checksAutomatically }, set: { updates.setChecksAutomatically($0) }
            ))
            LabeledContent {
                Button(updates.waiting.map { "Update to \($0.name)…" } ?? "Check for Updates…") { updates.check() }
            } label: {
                Text(updates.waiting.map { "Wavelane \($0.name) is available" } ?? "Last checked")
                Text(lastCheck)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Once a day Wavelane asks GitHub if there is a newer version. It always asks before installing one: it has to quit for that, and an output whose volume it controls then plays at full volume.")
                .settingsNote()
        }
    }

    private var lastCheck: String {
        guard let date = updates.lastCheck else { return "Never" }
        let time = DateFormatter()
        time.dateStyle = .medium
        time.timeStyle = .short
        time.doesRelativeDateFormatting = true
        return (updates.waiting == nil ? "" : "Last checked: ") + time.string(from: date)
    }
}

private struct PermissionLine: View {
    let title: String
    let isGranted: Bool

    var body: some View {
        LabeledContent(title) {
            Label(isGranted ? "Allowed" : "Not allowed", systemImage: isGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(isGranted ? Color.green : Color.orange)
        }
    }
}

/// macOS does not tell when this permission changes.
private struct AccessibilityLine: View {
    let title: String
    @State private var isGranted = AccessibilityPermission.isGranted

    var body: some View {
        PermissionLine(title: title, isGranted: isGranted)
            .task {
                while !Task.isCancelled {
                    isGranted = AccessibilityPermission.isGranted
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }
}

// MARK: Outputs

private struct OutputsPage: View {
    let model: MixerModel

    private var list: OutputPriorityList {
        OutputPriorityList(priority: model.snapshot.outputPriority, devices: model.snapshot.devices)
    }

    private func send(_ order: [DeviceUID]) { model.send(.setOutputPriority(order)) }

    var body: some View {
        let list = list
        Section {
            if list.preferred.isEmpty {
                Text("None yet. macOS chooses the output by itself.").foregroundStyle(.secondary)
            }
            ForEach(Array(list.preferred.enumerated()), id: \.element.id) { index, item in
                row(item, place: index + 1, in: list)
            }
        } header: {
            Text("Preferred Outputs")
        } footer: {
            Text("When one of these is connected, Wavelane switches to the highest one. Drag to change the order.")
                .settingsNote()
        }
        if !list.others.isEmpty {
            Section("Other Outputs") {
                ForEach(list.others) { item in
                    HStack(spacing: 8) {
                        symbol(item)
                        Text(item.name)
                        Spacer()
                        Button("Add") { send(list.adding(item.uid)) }
                            .accessibilityLabel("Add \(item.name) to the preferred outputs")
                    }
                }
            }
        }
    }

    private func row(_ item: OutputPriorityList.Item, place: Int, in list: OutputPriorityList) -> some View {
        HStack(spacing: 8) {
            Text("\(place)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14)
            symbol(item)
            Text(item.name).foregroundStyle(item.device == nil ? .secondary : .primary)
            Spacer()
            Button("Remove \(item.name)", systemImage: "minus.circle") { send(list.removing(item.uid)) }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove from the preferred outputs")
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(.rect)
        .draggable(item.uid)
        .dropDestination(for: String.self) { dropped, _ in
            guard let uid = dropped.first, uid != item.uid, list.preferred.contains(where: { $0.uid == uid }) else { return false }
            send(list.moving(uid, to: item.uid))
            return true
        }
        .contextMenu {
            Button("Move Up") { send(list.moving(item.uid, by: -1)) }.disabled(place == 1)
            Button("Move Down") { send(list.moving(item.uid, by: 1)) }.disabled(place == list.preferred.count)
        }
        .accessibilityAction(named: "Move Up") { send(list.moving(item.uid, by: -1)) }
        .accessibilityAction(named: "Move Down") { send(list.moving(item.uid, by: 1)) }
    }

    @ViewBuilder private func symbol(_ item: OutputPriorityList.Item) -> some View {
        if let device = item.device {
            OutputSymbol(kind: device.outputKind, isBluetooth: device.transport == .bluetooth)
        } else {
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary).frame(width: 24, height: 22)
        }
    }
}

// MARK: Volume keys

private struct ShortcutsPage: View {
    let model: MixerModel
    let onShowPermissions: () -> Void

    private var shortcuts: Shortcuts { model.shortcuts }

    var body: some View {
        if !AccessibilityPermission.isGranted {
            Section {
                HStack {
                    Label("Wavelane is not allowed to answer the volume keys yet.", systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                    Spacer()
                    Button("Permissions…", action: onShowPermissions)
                }
            }
        }
        Section {
            LabeledContent("Volume up, down and mute") {
                HStack(spacing: 10) {
                    ForEach([VolumeKey.up, .down, .mute], id: \.self) { key in
                        Image(systemName: key.symbol).accessibilityLabel(key.name)
                    }
                }
                .foregroundStyle(.secondary)
            }
            Picker("After choosing another output or app", selection: Binding(
                get: { model.volumeKeys.staysWithLast },
                set: { model.volumeKeys.staysWithLast = $0 }
            )) {
                Text("Return to Main Output").tag(false)
                Text("Stay with Last Used").tag(true)
            }
        } header: {
            Text("Volume Keys")
        } footer: {
            Text("Press a volume key, then click the display that appears to choose what the keys control.")
                .settingsNote()
        }
        Section {
            ForEach(ShortcutAction.allCases, id: \.self) { action in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(action.title) { ShortcutField(action: action, shortcuts: shortcuts) }
                    if let problem = shortcuts.problem, problem.action == action {
                        Text(problem.what.text).font(.callout).foregroundStyle(.red)
                    }
                }
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            HStack(alignment: .top) {
                Text("Click a shortcut and press the new keys: a volume key or any other, with ⌃, ⌥, ⇧ or ⌘. Delete removes it, Esc keeps it.")
                    .settingsNote()
                Spacer()
                Button("Restore All") { shortcuts.restoreStandard() }.disabled(shortcuts.isStandard)
            }
        }
    }
}

// MARK: Presets

private struct PresetsPage: View {
    let model: MixerModel
    let onSaveProfile: () -> Void
    @State private var deleting: Deletion?

    private struct Deletion {
        let name: String
        let perform: () -> Void
    }

    var body: some View {
        Section {
            if model.presets.all.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            ForEach(model.presets.all, id: \.name) { preset in
                HStack {
                    Text(preset.name)
                    Spacer()
                    trash(preset.name) { model.presets.delete(preset.name) }
                }
            }
        } header: {
            Text("Equalizer Presets")
        } footer: {
            Text("To make one, set an equalizer and choose “Save as Preset…” in its menu.").settingsNote()
        }
        Section {
            if model.snapshot.profiles.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            ForEach(model.snapshot.profiles, id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    if model.snapshot.activeProfile == name {
                        Label("In use", systemImage: "checkmark").foregroundStyle(.secondary)
                    } else {
                        Button("Use") { model.send(.applyProfile(name)) }.accessibilityLabel("Use \(name)")
                    }
                    trash(name) { model.send(.deleteProfile(name)) }
                }
            }
        } header: {
            Text("Profiles")
        } footer: {
            HStack(alignment: .top) {
                Text("A profile remembers the volume, mute, output and equalizer of every app.").settingsNote()
                Spacer()
                Button("Save Current…", action: onSaveProfile)
                    .disabled(model.snapshot.profiles.count >= Config.profileLimit)
            }
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) { deleting?.perform() }
        } message: {
            Text("This cannot be undone. What you hear now does not change.")
        }
    }

    private func trash(_ name: String, perform: @escaping () -> Void) -> some View {
        Button("Delete \(name)", systemImage: "trash") { deleting = Deletion(name: name, perform: perform) }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Delete")
    }
}

// MARK: About

/// Where a donation is asked for, and the only place: never in the panel,
/// and never by a message that comes up on its own.
private struct AboutPage: View {
    private static let sponsors = URL(string: "https://github.com/sponsors/nirhason")!

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    var body: some View {
        Section {
            LabeledContent("Version", value: version)
            LabeledContent("Licence", value: "MIT, open source")
        } header: {
            Text("Wavelane")
        }
        Section {
            HStack {
                Label {
                    Text("Support Wavelane")
                } icon: {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                }
                Spacer()
                Link("Donate…", destination: Self.sponsors)
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Donate through GitHub Sponsors")
            }
        } header: {
            Text("Donations")
        } footer: {
            Text("Wavelane is free, with no locked features. If it is useful to you, you can give once or monthly through GitHub Sponsors, which opens in your browser.")
                .settingsNote()
        }
    }
}

private extension Text {
    /// What stands under a group of settings.
    func settingsNote() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
