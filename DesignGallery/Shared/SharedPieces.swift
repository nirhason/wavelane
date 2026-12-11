import SwiftUI

// Pieces that open from every direction's panel: the 10-band equalizer, the
// per-app output picker, the device pickers and the right-click actions.

// MARK: - Equalizer

struct EQEditor: View {
    let title: String
    @Bindable var eq: SampleEQ
    let theme: Theme

    private let bandHeight: CGFloat = 120

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Equalizer")
                        .font(theme.font(13, .semibold))
                    Text(title)
                        .font(theme.font(11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu(eq.preset) {
                    ForEach(SampleEQ.presets, id: \.name) { preset in
                        Button(preset.name) { eq.apply(preset.name) }
                    }
                }
                .fixedSize()
                .controlSize(.small)
                .accessibilityLabel("Preset")
                Toggle("On", isOn: $eq.isOn)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .tint(theme.accent)
                    .accessibilityLabel("Equalizer on")
            }

            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .trailing) {
                    Text("+12")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("−12")
                }
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 20, height: bandHeight)

                ForEach(SampleEQ.bands.indices, id: \.self) { index in
                    VStack(spacing: 5) {
                        band(index)
                            .frame(width: 24, height: bandHeight)
                        Text(SampleEQ.bands[index])
                            .font(.system(size: 9, weight: .medium, design: theme.design))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .opacity(eq.isOn ? 1 : 0.45)

            Text("Hz · drag a band, or use the arrow keys")
                .font(theme.font(10))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(width: 340)
    }

    private func band(_ index: Int) -> some View {
        let position = Binding<Double>(
            get: { (eq.gains[index] + 12) / 24 },
            set: { newValue in
                eq.gains[index] = ((newValue * 24 - 12) * 2).rounded() / 2
                eq.preset = "Custom"
                eq.isOn = true
            }
        )
        let gain = eq.gains[index]
        return CustomSlider(
            label: "\(SampleEQ.bands[index]) hertz",
            valueText: String(format: "%+.1f decibels", gain),
            position: position, axis: .vertical, inset: 6, step: 1.0 / 24
        ) { interaction, size in
            let travel = size.height - 12
            let y = 6 + travel * (1 - position.wrappedValue)
            let middle = size.height / 2
            ZStack(alignment: .top) {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(width: 4)
                // From the 0 dB line to the thumb.
                Capsule()
                    .fill(theme.accent.opacity(0.85))
                    .frame(width: 4, height: max(4, abs(y - middle)))
                    .offset(y: min(y, middle))
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
                    .overlay(Circle().stroke(theme.accent, lineWidth: interaction.focused ? 2 : 0))
                    .frame(width: 12, height: 12)
                    .scaleEffect(interaction.active ? 1.15 : 1)
                    .offset(y: y - 6)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
        }
    }
}

/// A button that opens the equalizer next to itself. The label is the
/// direction's own; it is told whether the equalizer is on.
struct EQButton<Label: View>: View {
    let title: String
    let eq: SampleEQ
    let theme: Theme
    var arrowEdge: Edge = .trailing
    @ViewBuilder var label: (Bool) -> Label

    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: { label(eq.isOn) }
            .buttonStyle(.plain)
            .popover(isPresented: $isOpen, arrowEdge: arrowEdge) {
                EQEditor(title: title, eq: eq, theme: theme)
            }
            .help("Equalizer")
            .accessibilityLabel("\(title) equalizer")
            .accessibilityValue(eq.isOn ? eq.preset : "Off")
    }
}

// MARK: - Menus

/// The per-app output picker: follow the system, or play through one device.
struct RouteMenu<Label: View>: View {
    @Bindable var app: SampleApp
    let mixer: SampleMixer
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            Picker("Play \(app.name) through", selection: $app.routeID) {
                Text("System Output (\(mixer.output.name))").tag(String?.none)
                Divider()
                ForEach(mixer.outputs) { device in
                    SwiftUI.Label(device.name, systemImage: device.symbol).tag(String?.some(device.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Output for \(app.name): \(mixer.destination(of: app).name)")
        .accessibilityLabel("\(app.name) output")
        .accessibilityValue(mixer.route(of: app)?.name ?? "System output")
    }
}

struct DeviceMenu<Label: View>: View {
    let title: String
    let devices: [SampleDevice]
    @Binding var selection: String
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(devices) { device in
                    SwiftUI.Label(device.name, systemImage: device.symbol).tag(device.id)
                }
            }
            .pickerStyle(.inline)
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(title) device")
        .accessibilityValue(devices.first { $0.id == selection }?.name ?? "")
    }
}

extension View {
    /// Right-click on an app: pin, hide, exclude.
    func appActions(_ app: SampleApp) -> some View {
        contextMenu {
            Button(app.favourite ? "Unpin" : "Pin to Top") { app.favourite.toggle() }
            Button(app.hidden ? "Show in List" : "Hide from List") { app.hidden.toggle() }
            Divider()
            Button(app.excluded ? "Let Wavelane Control It" : "Leave It Alone (Exclude)") { app.excluded.toggle() }
        }
    }
}

/// The footer's gear menu, the same everywhere.
struct GearMenu<Label: View>: View {
    let mixer: SampleMixer
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu {
            Toggle("Show Hidden Apps", isOn: Bindable(mixer).showHidden)
            Divider()
            Button("Settings…") {}
            Button("Permissions…") {}
            Divider()
            Button("Quit Wavelane") {}
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Settings")
    }
}
