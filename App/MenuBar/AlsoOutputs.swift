import AudioEngine
import SwiftUI

/// Which outputs can play along with another one, and which do.
struct AlsoOutputChoices {
    struct Item: Equatable, Identifiable {
        var id: DeviceUID { device.uid }
        let device: DeviceInfo
        let isChosen: Bool
    }

    let chosen: [DeviceUID]
    let items: [Item]

    /// `first`: the output that plays anyway, and is no choice here.
    init(chosen: [DeviceUID], devices: [DeviceInfo], first: DeviceUID?) {
        self.chosen = chosen
        items = devices.filter { $0.supportsAppSessions && $0.uid != first }
            .map { Item(device: $0, isChosen: chosen.contains($0.uid)) }
    }

    /// Those that play along now.
    var playing: [DeviceInfo] { items.filter(\.isChosen).map(\.device) }

    /// The list once this one was clicked. An output that is not connected
    /// keeps its place.
    func toggling(_ uid: DeviceUID) -> [DeviceUID] {
        chosen.contains(uid) ? chosen.filter { $0 != uid } : chosen + [uid]
    }
}

/// The part of an output menu that adds outputs to the one chosen above it.
struct AlsoOutputsMenu: View {
    let choices: AlsoOutputChoices
    let onChange: ([DeviceUID]) -> Void

    var body: some View {
        if !choices.items.isEmpty {
            Section("Also Play On") {
                ForEach(choices.items) { item in
                    Toggle(isOn: Binding(get: { item.isChosen }, set: { _ in onChange(choices.toggling(item.id)) })) {
                        Label(item.device.name, systemImage: item.device.outputKind.symbol).labelStyle(.titleAndIcon)
                    }
                }
            }
        }
    }
}

/// An output that plays along with the one in use: which it is, how loud,
/// and the way to stop it.
struct AlsoPlayingRow: View {
    static let height: CGFloat = 26

    let device: DeviceInfo
    /// Nil for an output whose volume cannot be set.
    let state: EndpointState?
    /// Its sound kept failing and was given up on.
    let isStopped: Bool
    let onLevel: (Float, _ final: Bool) -> Void
    let onMute: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void

    @State private var held = HeldValue<Float>()

    private var level: Float { held.value ?? state?.level ?? 1 }
    private var muted: Bool { state?.muted ?? false }

    var body: some View {
        HStack(spacing: 8) {
            OutputSymbol(kind: device.outputKind, isBluetooth: device.transport == .bluetooth)
                .foregroundStyle(Clear.accent)
                .accessibilityHidden(true)
            Text(device.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 112, alignment: .leading)
                .help("\(device.name) plays along. A wireless one may be heard a moment after the others.")
            if isStopped {
                Text("Stopped responding").font(.system(size: 11)).foregroundStyle(Clear.quiet)
                Spacer(minLength: 0)
                Button("Try Again", action: onRetry).controlSize(.small)
            } else {
                HStack(spacing: 8) {
                    MuteButton(
                        name: device.name, symbol: Symbols.volume(level: level, muted: muted), muted: muted, size: 11,
                        prominent: false, action: onMute
                    )
                    ClearSlider(
                        label: "\(device.name) volume", valueText: Percent.text(level),
                        position: Binding(
                            get: { Double(level) },
                            set: { held.set(Float($0)); onLevel(Float($0), false) }
                        ),
                        muted: muted,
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
                .disabled(state == nil)
                .opacity(state == nil ? 0.45 : 1)
                .onChange(of: state?.level) { held.engineChanged() }
            }
            Button("Stop playing on \(device.name)", systemImage: "xmark.circle.fill", action: onRemove)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Clear.faint)
                .help("Stop playing on \(device.name)")
        }
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(device.name), playing along")
    }
}
