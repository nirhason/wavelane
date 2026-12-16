import AudioEngine
import SwiftUI

/// Glass for the sidebar only; the content is drawn plainly on the window.
/// The same device can be edited three ways: as a list, with cables, and in
/// a matrix.
struct RoutingView: View {
    let routing: RoutingModel
    /// Off for pictures, which cannot show glass.
    var onGlass = true

    var body: some View {
        HStack(spacing: 0) {
            RoutingSidebar(routing: routing)
                .modifier(SidebarSheet(onGlass: onGlass))
                .frame(width: 232)
                .padding(8)
            if let device = routing.selected {
                RoutingDetail(routing: routing, device: device)
                    .id(device.id)
            } else {
                RoutingEmpty(routing: routing)
            }
        }
        .frame(minWidth: RoutingWindowController.minimumSize.width, minHeight: RoutingWindowController.minimumSize.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
    }
}

extension RoutingModel {
    func act(on notice: RoutingNotice, device: VirtualDevice?) {
        switch notice {
        case .safeMode: mixer.send(.leaveSafeMode)
        case .installDriver, .updateDriver: DriverPackage.install.open()
        case .allowMicrophone: SystemSettings.open(privacy: "Privacy_Microphone")
        case .allowAudio: SystemSettings.open(privacy: "Privacy_AudioCapture")
        case .stopped: if let device { mixer.send(.retryVirtualDevice(device.id)) }
        case .restartForDriver: break
        }
    }
}

enum SystemSettings {
    @MainActor static func open(privacy anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}

private struct RoutingEmpty: View {
    let routing: RoutingModel

    var body: some View {
        VStack(spacing: 14) {
            Text("A virtual device carries sound between apps: send apps and microphones into it, then choose it as the microphone in a call, a stream or a recording.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if let notice = RoutingNotice.choose(for: routing.mixer.snapshot, device: nil) {
                RoutingNoticeView(notice: notice) { routing.act(on: notice, device: nil) }
                    .frame(maxWidth: 520)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Sidebar

private struct RoutingSidebar: View {
    let routing: RoutingModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Virtual Devices")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 44)
                .padding(.bottom, 4)

            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }

            Spacer(minLength: 8)

            Button(action: routing.addDevice) {
                Label("New Device", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
            }
            .buttonStyle(.glass)
            .disabled(!routing.canAddDevice)
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var rows: some View {
        VStack(spacing: 4) {
            ForEach(routing.devices) { device in
                let selected = device.id == routing.selected?.id
                Button { routing.selectedID = device.id } label: {
                    SidebarRow(routing: routing, device: device, selected: selected)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(device.isOn ? "Turn Off" : "Turn On") { routing.change(device.id) { $0.isOn.toggle() } }
                    Button("Remove “\(device.name)”…") { RemoveDevicePrompt.ask(device, routing) }
                }
                .accessibilityLabel("\(device.name), \(device.channels) channels, \(device.isOn ? "on" : "off")")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Other apps may be set to the device, so it is never removed by a slip.
@MainActor
enum RemoveDevicePrompt {
    static func ask(_ device: VirtualDevice, _ routing: RoutingModel) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(device.name)”?"
        alert.informativeText = "Apps that use it as a microphone or a speaker will have to choose another. To keep it for later, turn it off instead."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { routing.removeDevice(device.id) }
    }
}

private struct SidebarSheet: ViewModifier {
    let onGlass: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        if onGlass {
            content.glassSheet(in: shape)
        } else {
            content.background {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            }
        }
    }
}

private struct SidebarRow: View {
    let routing: RoutingModel
    let device: VirtualDevice
    let selected: Bool

    private var summary: String {
        guard device.isOn else { return "Off" }
        return "\(device.channels) channels · \(device.sources.count) source\(device.sources.count == 1 ? "" : "s")"
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(device.isOn ? Clear.accent : Color.gray, in: .rect(cornerRadius: 7))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(summary)
                    .font(.system(size: 10.5))
                    .opacity(0.7)
            }
            Spacer(minLength: 4)
            if device.isOn {
                MeterReader(meter: { routing.level(of: device) }) { reading in
                    Capsule()
                        .fill(selected ? Color.white.opacity(0.3) : Color.primary.opacity(0.12))
                        .frame(width: 4, height: 22)
                        .overlay(alignment: .bottom) {
                            Capsule()
                                .fill(selected ? Color.white : Color.primary.opacity(0.6))
                                .frame(height: 22 * reading.position)
                        }
                }
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: 42)
        .background(selected ? Clear.accent : Color.clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }
}

// MARK: - Detail

private struct RoutingDetail: View {
    @Bindable var routing: RoutingModel
    let device: VirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let notice = RoutingNotice.choose(for: routing.mixer.snapshot, device: device) {
                        RoutingNoticeView(notice: notice) { routing.act(on: notice, device: device) }
                    }
                    Group {
                        switch routing.editor {
                        case .list: RoutingListEditor(routing: routing, device: device)
                        case .cables: RoutingCableEditor(routing: routing, device: device)
                        case .matrix: RoutingMatrixEditor(routing: routing, device: device)
                        }
                        RoutingMonitors(routing: routing, device: device)
                    }
                    .opacity(device.isOn ? 1 : 0.5)
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    DeviceNameField(name: device.name) { name in routing.change(device.id) { $0.name = name } }
                        .frame(maxWidth: 260)
                    Text("Other apps see it as a microphone and as a speaker.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Picker("Editor", selection: $routing.editor) {
                    ForEach(RoutingEditor.allCases) { editor in
                        Label(editor.label, systemImage: editor.symbol).tag(editor)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Toggle("On", isOn: Binding(get: { device.isOn }, set: { on in routing.change(device.id) { $0.isOn = on } }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Device on")
                    .help(device.isOn ? "Turn the device off" : "Turn the device on")
            }
            HStack(spacing: 18) {
                Menu {
                    Picker("Channels", selection: Binding(
                        get: { device.channels }, set: { count in routing.change(device.id) { $0.channels = count } }
                    )) {
                        ForEach(RoutingWords.channelCounts, id: \.self) { Text("\($0) channels").tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("\(device.channels) channels")
                }
                .fixedSize()
                .controlSize(.small)
                Toggle("Let other apps play into it", isOn: Binding(
                    get: { device.isOpen }, set: { open in routing.change(device.id) { $0.isOpen = open } }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .help("Off: only what is routed here reaches the device. On: any app may also choose it as its speaker.")
                Spacer()
                Button("Remove…") { RemoveDevicePrompt.ask(device, routing) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .help("Remove “\(device.name)”")
            }
        }
    }
}

/// The device's name. Other apps see it, so it changes when the typing is
/// done and not with every letter.
private struct DeviceNameField: View {
    let name: String
    let onCommit: (String) -> Void
    @State private var text: String
    @FocusState private var editing: Bool

    init(name: String, onCommit: @escaping (String) -> Void) {
        self.name = name
        self.onCommit = onCommit
        _text = State(initialValue: name)
    }

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .semibold))
            .focused($editing)
            .onSubmit { editing = false }
            .onExitCommand {
                text = name
                editing = false
            }
            .onChange(of: editing) { if !editing { commit() } }
            .onChange(of: name) { if !editing { text = name } }
            .onDisappear(perform: commit)
            .accessibilityLabel("Device name")
    }

    private func commit() {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return text = name }
        if typed != name { onCommit(typed) }
    }
}

// MARK: - Listeners

/// Where the device is listened to. Shared by all three editors.
private struct RoutingMonitors: View {
    let routing: RoutingModel
    let device: VirtualDevice

    private var free: [DeviceInfo] {
        routing.outputs(for: device)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoutingCaption(title: "Listen through", symbol: "headphones") {
                Menu {
                    ForEach(free) { output in
                        Button(output.name) { routing.addMonitor(output, to: device.id) }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                .controlSize(.small)
                .disabled(free.isEmpty)
                .accessibilityLabel("Add a device to listen through")
            }
            if device.monitors.isEmpty {
                Text("Nobody is listening here. The device still works for the apps that use it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(device.monitors) { monitor in
                MonitorRow(routing: routing, device: device, monitor: monitor, free: free)
                let twice = routing.heardTwice(on: monitor, of: device)
                if !twice.isEmpty {
                    Text("Heard twice here, because it also plays on this output by itself: \(twice.formatted(.list(type: .and))).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 32)
                }
            }
        }
    }
}

private struct MonitorRow: View {
    let routing: RoutingModel
    let device: VirtualDevice
    let monitor: RoutingMonitor
    let free: [DeviceInfo]

    var body: some View {
        let output = routing.mixer.device(monitor.deviceUID)
        let name = output?.name ?? monitor.name
        HStack(spacing: 10) {
            Image(systemName: output?.outputKind.symbol ?? "hifispeaker")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            Menu {
                Picker("Listen through", selection: Binding(get: { monitor.deviceUID }, set: move)) {
                    Label(name, systemImage: output?.outputKind.symbol ?? "hifispeaker").tag(monitor.deviceUID)
                    ForEach(free) { Label($0.name, systemImage: $0.outputKind.symbol).tag($0.uid) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text(output == nil ? "\(name) (not connected)" : name)
                        .font(.system(size: 13))
                        .foregroundStyle(output == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 190, alignment: .leading)
                .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Listen through device")
            .accessibilityValue(name)
            MuteButton(
                name: name, symbol: monitor.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                muted: monitor.muted, size: 11, prominent: false
            ) { routing.changeMonitor(monitor.id, of: device.id) { $0.muted.toggle() } }
            ClearSlider(
                label: "Listening volume", valueText: RoutingPercent.text(monitor.volume),
                position: Binding(
                    get: { Double(monitor.volume) }, set: { routing.dragMonitor(monitor.id, of: device.id, to: $0) }
                ),
                muted: monitor.muted, meter: { routing.reading(of: monitor, of: device) },
                onEditingChanged: { routing.dragging($0, of: device.id) }
            )
            .frame(maxWidth: 260)
            Spacer(minLength: 0)
            RoutingRemoveButton(label: "Stop listening through \(name)") {
                routing.removeMonitor(monitor.id, of: device.id)
            }
        }
        .frame(height: 30)
    }

    private func move(to uid: DeviceUID) {
        guard let output = routing.mixer.device(uid) else { return }
        routing.changeMonitor(monitor.id, of: device.id) {
            $0.deviceUID = uid
            $0.name = output.name
        }
    }
}
