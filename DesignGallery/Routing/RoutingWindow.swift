import SwiftUI

// The routing window, in the chosen "Clear" design: where virtual devices
// are made, fed and listened to. Glass for the sidebar only; the content is
// drawn plainly on the window. The same device can be edited three ways
// (list, cables, matrix), so the owner can compare them on one device.

struct RoutingWindowView: View {
    let routing: SampleRouting

    var body: some View {
        HStack(spacing: 0) {
            RoutingSidebar(routing: routing)
                .frame(width: 232)
                .padding(8)
            if let device = routing.selected {
                RoutingDetail(routing: routing, device: device)
                    .id(device.id)
            } else {
                Text("No device selected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Sidebar

private struct RoutingSidebar: View {
    @Bindable var routing: SampleRouting

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Virtual Devices")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 44)
                .padding(.bottom, 4)

            ForEach(routing.devices) { device in
                Button {
                    routing.selectedID = device.id
                    routing.armed = nil
                } label: {
                    SidebarRow(device: device, selected: device.id == routing.selectedID)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(device.name), \(device.channels) channels, \(device.enabled ? "on" : "off")")
                .accessibilityAddTraits(device.id == routing.selectedID ? .isSelected : [])
            }

            Spacer(minLength: 8)

            Button(action: routing.addDevice) {
                Label("New Device", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 22)
            }
            .buttonStyle(.glass)
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .padding(8)
        .frame(maxHeight: .infinity, alignment: .top)
        .surface(in: .rect(cornerRadius: 18))
    }
}

private struct SidebarRow: View {
    let device: SampleVirtualDevice
    let selected: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "waveform")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(device.enabled ? Color.accentColor : Color.gray, in: .rect(cornerRadius: 7))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.7), lineWidth: 1)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(device.enabled ? "\(device.channels) channels · \(device.sources.count) sources" : "Off")
                    .font(.system(size: 10.5))
                    .opacity(0.7)
            }
            Spacer(minLength: 4)
            if device.enabled {
                LevelReader(level: { device.level }) { value in
                    Capsule()
                        .fill(selected ? Color.white.opacity(0.3) : Color.primary.opacity(0.12))
                        .frame(width: 4, height: 22)
                        .overlay(alignment: .bottom) {
                            Capsule()
                                .fill(selected ? Color.white : Color.primary.opacity(0.6))
                                .frame(height: max(0, 22 * value))
                        }
                }
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: 42)
        .background(selected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 10))
        .contentShape(.rect)
    }
}

// MARK: - Detail

private struct RoutingDetail: View {
    @Bindable var routing: SampleRouting
    @Bindable var device: SampleVirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch routing.editor {
                    case .list: RoutingListEditor(routing: routing, device: device)
                    case .cables: RoutingCableEditor(routing: routing, device: device)
                    case .matrix: RoutingMatrixEditor(routing: routing, device: device)
                    }
                    RoutingMonitors(routing: routing, device: device)
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .opacity(device.enabled ? 1 : 0.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    TextField("Name", text: $device.name)
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: 260)
                        .accessibilityLabel("Device name")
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
                Toggle("On", isOn: $device.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Device on")
                    .help(device.enabled ? "Turn the device off" : "Turn the device on")
            }
            HStack(spacing: 18) {
                Menu {
                    Picker("Channels", selection: Binding(get: { device.channels }, set: { device.setChannels($0) })) {
                        ForEach([2, 4, 6, 8, 16], id: \.self) { Text("\($0) channels").tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text("\(device.channels) channels")
                }
                .fixedSize()
                .controlSize(.small)
                Toggle("Let other apps play into it", isOn: $device.passThru)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    .help("Off: only what is routed here reaches the device. On: any app may also choose it as its speaker.")
                Spacer()
            }
        }
    }
}

// MARK: - Monitors

/// Where the device is listened to. Shared by all three editors.
struct RoutingMonitors: View {
    let routing: SampleRouting
    @Bindable var device: SampleVirtualDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoutingCaption(title: "Listen through", symbol: "headphones") {
                Menu {
                    ForEach(routing.physicalOutputs) { output in
                        Button(output.name) {
                            device.monitors.append(SampleMonitor(
                                id: "m-\(device.monitors.count)-\(output.id)", deviceID: output.id, volume: 0.8
                            ))
                        }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                .controlSize(.small)
                .accessibilityLabel("Add a device to listen through")
            }
            if device.monitors.isEmpty {
                Text("Nobody is listening here. The device still works for the apps that use it.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(device.monitors) { monitor in
                MonitorRow(routing: routing, device: device, monitor: monitor)
            }
        }
    }
}

private struct MonitorRow: View {
    let routing: SampleRouting
    let device: SampleVirtualDevice
    @Bindable var monitor: SampleMonitor

    var body: some View {
        let output = routing.physicalOutputs.first { $0.id == monitor.deviceID }
        HStack(spacing: 10) {
            Image(systemName: output?.symbol ?? "hifispeaker")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            DeviceMenu(title: "Listen through", devices: routing.physicalOutputs, selection: $monitor.deviceID) {
                HStack(spacing: 4) {
                    Text(output?.name ?? "No device")
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(width: 190, alignment: .leading)
                .contentShape(.rect)
            }
            RoutingMuteButton(muted: $monitor.muted, name: output?.name ?? "monitor")
            ClearSlider(
                label: "Listening volume", valueText: percent(monitor.volume), position: $monitor.volume,
                boostFrom: nil, muted: monitor.muted, level: { monitor.muted ? 0 : device.level * monitor.volume }
            )
            .frame(maxWidth: 260)
            Spacer(minLength: 0)
            RoutingRemoveButton(label: "Stop listening through \(output?.name ?? "this device")") {
                device.monitors.removeAll { $0.id == monitor.id }
            }
        }
        .frame(height: 30)
    }
}

// MARK: - Small shared pieces

struct RoutingCaption<Trailing: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            Spacer()
            trailing()
        }
        .foregroundStyle(.secondary)
    }
}

struct RoutingMuteButton: View {
    @Binding var muted: Bool
    let name: String

    var body: some View {
        Button { muted.toggle() } label: {
            Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(muted ? .tertiary : .secondary)
        .help(muted ? "Unmute" : "Mute")
        .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
    }
}

struct RoutingRemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle")
                .font(.system(size: 12))
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tertiary)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A source's icon: the app's own, or a symbol for an input device.
struct SourceIcon: View {
    let source: SampleSource
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let icon = source.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: source.symbol)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .background(Color.primary.opacity(0.08), in: .rect(cornerRadius: size * 0.26))
            }
        }
        .frame(width: size, height: size)
        .saturation(source.muted ? 0.2 : 1)
        .opacity(source.muted ? 0.6 : 1)
        .accessibilityHidden(true)
    }
}

/// The menu that adds an app or an input to a device.
struct AddSourceMenu: View {
    let routing: SampleRouting
    let device: SampleVirtualDevice

    var body: some View {
        Menu {
            Section("Apps") {
                ForEach(Array(routing.mixer.apps.enumerated()), id: \.element.id) { index, app in
                    Button(app.name) { device.sources.append(routing.appSource(index, volume: 1, to: 0)) }
                        .disabled(device.sources.contains { $0.name == app.name })
                }
            }
            Section("Inputs") {
                ForEach(Array(routing.physicalInputs.enumerated()), id: \.element.id) { index, input in
                    Button(input.name) {
                        device.sources.append(routing.inputSource(
                            index, mono: true, links: [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)]
                        ))
                    }
                    .disabled(device.sources.contains { $0.name == input.name })
                }
            }
        } label: {
            Label("Add Source", systemImage: "plus")
        }
        .fixedSize()
        .controlSize(.small)
    }
}
