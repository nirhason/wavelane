import AudioEngine
import SwiftUI

/// One line of the system section: what it is, which device, and how loud.
struct EndpointRow: View {
    let title: String
    let isInput: Bool
    let devices: [DeviceInfo]
    let selected: DeviceInfo?
    /// Nil for a row with a device choice only (Sound Effects).
    let state: EndpointState?
    let onSelect: (DeviceUID) -> Void
    var onLevel: (Float, _ final: Bool) -> Void = { _, _ in }
    var onMute: (Bool) -> Void = { _ in }

    /// The slider's own value while the user drags it, so it never jumps back
    /// to an older level arriving from the engine.
    @State private var dragLevel: Float?

    private var level: Float { dragLevel ?? state?.level ?? 0 }
    private var isAdjustable: Bool { state.map { $0.control != .unavailable } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: Symbols.device(selected?.transport ?? .other, isInput: isInput))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                deviceMenu
            }
            if let state {
                HStack(spacing: 10) {
                    Button {
                        onMute(!state.muted)
                    } label: {
                        Image(systemName: isInput
                            ? Symbols.microphone(muted: state.muted)
                            : Symbols.volume(level: level, muted: state.muted))
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(state.muted ? .secondary : .primary)
                    .help(state.muted ? "Unmute" : "Mute")
                    .accessibilityLabel(state.muted ? "Unmute \(title)" : "Mute \(title)")

                    Slider(
                        value: Binding(
                            get: { Double(level) },
                            set: { newValue in
                                dragLevel = Float(newValue)
                                onLevel(Float(newValue), false)
                            }
                        ),
                        in: 0...1,
                        onEditingChanged: { editing in
                            guard !editing, let final = dragLevel else { return }
                            onLevel(final, true)
                            dragLevel = nil
                        }
                    )
                    .controlSize(.small)
                    .accessibilityLabel("\(title) volume")

                    Text(level, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                .disabled(!isAdjustable)
                .opacity(isAdjustable ? 1 : 0.45)
            }
        }
    }

    private var deviceMenu: some View {
        Menu {
            ForEach(devices) { device in
                Button {
                    onSelect(device.uid)
                } label: {
                    if device.uid == selected?.uid {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            Text(selected?.name ?? "No device")
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: 190, alignment: .trailing)
        .accessibilityLabel("\(title) device")
    }
}
