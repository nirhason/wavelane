import AudioEngine
import SwiftUI

/// One line of the system part: what it is, which device, and how loud.
struct EndpointRow: View {
    let title: String
    let isInput: Bool
    let devices: [DeviceInfo]
    let selected: DeviceInfo?
    /// Nil for a row with a device choice only (Sound Effects).
    let state: EndpointState?
    var meter: () -> MeterReading = { .silent }
    let onSelect: (DeviceUID) -> Void
    var onLevel: (Float, _ final: Bool) -> Void = { _, _ in }
    var onMute: (Bool) -> Void = { _ in }
    /// The output's own equaliser and balance; nil where there is none to
    /// open (the input, an output that cannot have one).
    var tone: (inUse: Bool, isEditing: Bool, onToggle: () -> Void)?

    @State private var held = HeldValue<Float>()

    private var level: Float { held.value ?? state?.level ?? 0 }
    private var isAdjustable: Bool { state.map { $0.control != .unavailable } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                deviceMenu
            }
            if let state {
                // The equaliser's button stands outside what a volume that
                // is not ours to set greys out.
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            onMute(!state.muted)
                        } label: {
                            Image(systemName: isInput
                                ? Symbols.microphone(muted: state.muted)
                                : Symbols.volume(level: level, muted: state.muted))
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 22, height: 20)
                                .contentShape(.rect)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(state.muted ? .secondary : .primary)
                        .help(state.muted ? "Unmute" : "Mute")
                        .accessibilityLabel(state.muted ? "Unmute \(title)" : "Mute \(title)")

                        ClearSlider(
                            label: "\(title) volume", valueText: Percent.text(level),
                            position: Binding(
                                get: { Double(level) },
                                set: { newValue in
                                    held.set(Float(newValue))
                                    onLevel(Float(newValue), false)
                                }
                            ),
                            muted: state.muted, meter: meter,
                            onEditingChanged: { editing in
                                if editing {
                                    held.begin()
                                } else {
                                    held.end()
                                    if let final = held.value { onLevel(final, true) }
                                }
                            }
                        )
                    }
                    .disabled(!isAdjustable)
                    .opacity(isAdjustable ? 1 : 0.45)
                    .onChange(of: state.level) { held.engineChanged() }
                    .onChange(of: state.deviceUID) { held = HeldValue() }
                    if let tone {
                        ToneButton(name: title, inUse: tone.inUse, isEditing: tone.isEditing, action: tone.onToggle)
                    }
                }
            }
        }
    }

    private var deviceMenu: some View {
        Menu {
            Picker("\(title) device", selection: Binding(
                get: { selected?.uid ?? "" },
                set: { onSelect($0) }
            )) {
                ForEach(devices) { device in
                    Label(device.name, systemImage: Symbols.device(device.transport, isInput: isInput)).tag(device.uid)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(selected?.name ?? "No device")
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 250, alignment: .trailing)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(title) device")
        .accessibilityValue(selected?.name ?? "No device")
    }
}
