import AudioEngine
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, outputs, shortcuts, presets, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .outputs: "Devices"
        case .shortcuts: "Keyboard"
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
        AudioDriverSection(state: model.snapshot.driver)
    }
}

/// The only part of Wavelane that is installed outside the app itself.
private struct AudioDriverSection: View {
    let state: DriverState

    private var status: String {
        switch state {
        case .missing: "Not installed"
        case .notLoaded: "Waiting for a restart of the Mac"
        case .outdated: "From another version"
        case .ready: "Installed"
        }
    }

    var body: some View {
        Section {
            LabeledContent("Audio driver", value: status)
            HStack {
                Spacer()
                if state != .ready {
                    Button(state == .outdated ? "Update…" : "Install…") { DriverPackage.install.open() }
                }
                if state != .missing {
                    Button("Remove…") { DriverPackage.remove.open() }
                }
            }
        } header: {
            Text("Virtual Devices")
        } footer: {
            Text("The virtual devices of the Routing window live in an audio driver. The mixer works without it. Drag the app to the Trash and the driver stays, so remove it here first.")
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
            Section {
                ForEach(list.others) { item in
                    HStack(spacing: 8) {
                        symbol(item)
                        Text(item.name)
                        Spacer()
                        if let device = item.device { SampleRateMenu(device: device, model: model) }
                        Button("Add") { send(list.adding(item.uid)) }
                            .accessibilityLabel("Add \(item.name) to the preferred outputs")
                            .help("Add to the preferred outputs")
                        VisibilityButton(name: item.name, uid: item.uid, hidden: model.hiddenDevices)
                    }
                }
            } header: {
                Text("Other Outputs")
            } footer: {
                Text("The sample rate belongs to the device: every app that plays there gets it. 48 kHz suits most sound.")
                    .settingsNote()
            }
        }
        CorrectionSection(model: model)
        Section {
            ForEach(model.snapshot.devices.filter { $0.isAlive && $0.inputChannels > 0 }, id: \.inputRow) { device in
                HStack(spacing: 8) {
                    Image(systemName: Symbols.input(device.transport)).frame(width: 24, height: 22)
                    Text(device.name)
                    Spacer()
                    SampleRateMenu(device: device, model: model)
                    VisibilityButton(name: device.name, uid: device.uid, hidden: model.hiddenDevices)
                }
            }
        } header: {
            Text("Inputs")
        } footer: {
            Text("Click the eye to keep a device out of Wavelane's lists. It goes on working, and one in use is always listed.")
                .settingsNote()
        }
    }

    private func row(_ item: OutputPriorityList.Item, place: Int, in list: OutputPriorityList) -> some View {
        HStack(spacing: 8) {
            Text("\(place)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14)
            symbol(item)
            Text(item.name).foregroundStyle(item.device == nil ? .secondary : .primary)
            Spacer()
            if let device = item.device { SampleRateMenu(device: device, model: model) }
            Button("Remove \(item.name)", systemImage: "minus.circle") { send(list.removing(item.uid)) }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove from the preferred outputs")
            VisibilityButton(name: item.name, uid: item.uid, hidden: model.hiddenDevices)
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

/// A device stands in several sections of the page. Each needs a name of its
/// own for its rows: with the same one twice, the form draws a row of one
/// section in the next.
extension DeviceInfo {
    fileprivate var correctionRow: String { "correction:\(uid)" }
    fileprivate var inputRow: String { "input:\(uid)" }
}

/// Headphones evened out by their model, one correction for each output.
private struct CorrectionSection: View {
    let model: MixerModel
    @State private var problem: String?

    private var outputs: [DeviceInfo] { model.snapshot.devices.filter(\.supportsOutputTone) }

    var body: some View {
        Section {
            ForEach(outputs, id: \.correctionRow) { device in
                let correction = model.snapshot.corrections[device.uid]
                HStack(spacing: 8) {
                    OutputSymbol(kind: device.outputKind, isBluetooth: device.transport == .bluetooth)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        if let correction { Text(correction.name).font(.callout).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button(correction == nil ? "Import…" : "Replace…") { bringIn(for: device) }
                        .accessibilityLabel("\(correction == nil ? "Import" : "Replace") the correction for \(device.name)")
                    if let correction {
                        Button("Remove", systemImage: "trash") { model.send(.setCorrection(nil, of: device.uid)) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove the correction")
                            .accessibilityLabel("Remove the correction for \(device.name)")
                        Toggle("Correction for \(device.name)", isOn: Binding(
                            get: { correction.isOn },
                            set: { on in
                                var changed = correction
                                changed.isOn = on
                                model.send(.setCorrection(changed, of: device.uid))
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                    }
                }
            }
        } header: {
            Text("Headphone Correction")
        } footer: {
            Text("Evens out the sound of your model of headphones. Find the model on [autoeq.app](https://autoeq.app), download its ParametricEQ file and import it here.")
                .settingsNote()
                .alert("This file cannot be used", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("OK") {}
                } message: {
                    Text(problem ?? "")
                }
        }
    }

    private func bringIn(for device: DeviceInfo) {
        guard let url = CorrectionImport.chooseFile() else { return }
        do {
            model.send(.setCorrection(try CorrectionImport.read(url), of: device.uid))
        } catch {
            problem = CorrectionImport.explanation(error)
        }
    }
}

/// The device's sample rate: a choice where it offers one, and plain text
/// where it does not.
private struct SampleRateMenu: View {
    let device: DeviceInfo
    let model: MixerModel

    var body: some View {
        if device.sampleRates.count > 1 {
            Picker("Sample rate of \(device.name)", selection: Binding(
                get: { device.sampleRate },
                set: { model.send(.setSampleRate($0, of: device.uid)) }
            )) {
                // The rate in use is always listed, or the choice would look empty.
                ForEach(Set(device.sampleRates + [device.sampleRate]).sorted(), id: \.self) { rate in
                    Text(SampleRates.text(rate)).tag(rate)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Sample rate. 48 kHz suits most sound; 44.1 kHz is the rate of most music.")
        } else if device.sampleRate >= 1 {
            Text(SampleRates.text(device.sampleRate)).foregroundStyle(.secondary).help("This device has one sample rate")
        }
    }
}

/// An open eye for a device that is in the lists, a struck one for one that
/// is kept out of them.
private struct VisibilityButton: View {
    let name: String
    let uid: DeviceUID
    let hidden: HiddenDevices

    var body: some View {
        let isHidden = hidden.contains(uid)
        Button(isHidden ? "Show \(name)" : "Hide \(name)", systemImage: isHidden ? "eye.slash" : "eye") {
            hidden.set(uid, hidden: !isHidden)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(isHidden ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        .frame(width: 22)
        .help(isHidden ? "Hidden from Wavelane's lists. Click to show it." : "Hide from Wavelane's lists")
    }
}

// MARK: Keyboard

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
            rows(ShortcutAction.volume)
        } header: {
            Text("Shortcuts")
        }
        Section {
            rows(ShortcutAction.playingApp)
        } footer: {
            Text("The playing app is the one in front if it plays, or else the one that started last.").settingsNote()
        }
        Section {
            rows([.togglePanel])
        } footer: {
            HStack(alignment: .top) {
                Text("Click a shortcut and press the new keys: a volume key or any other, with ⌃, ⌥, ⇧ or ⌘. Delete removes it, Esc keeps it.")
                    .settingsNote()
                Spacer()
                Button("Restore All") { shortcuts.restoreStandard() }.disabled(shortcuts.isStandard)
            }
        }
    }

    private func rows(_ actions: [ShortcutAction]) -> some View {
        ForEach(actions, id: \.self) { action in
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(action.title) { ShortcutField(action: action, shortcuts: shortcuts) }
                if let problem = shortcuts.problem, problem.action == action {
                    Text(problem.what.text).font(.callout).foregroundStyle(.red)
                }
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

/// The only place that asks for a donation: never the panel, and never a
/// message that comes up on its own.
private struct AboutPage: View {
    @State private var isReporting = false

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
                Text("Something not working?")
                Spacer()
                Button("Report a Problem…") { isReporting = true }
            }
        } header: {
            Text("Help")
        } footer: {
            Text("You see everything in the report first. Nothing is sent unless you send it.").settingsNote()
        }
        .sheet(isPresented: $isReporting) { ProblemReportView() }
        Section {
            HStack {
                Label {
                    Text("Support Wavelane")
                } icon: {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                }
                Spacer()
                Link("Donate…", destination: ProjectLinks.sponsors)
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
