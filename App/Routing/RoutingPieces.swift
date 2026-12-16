import AppKit
import AudioEngine
import SwiftUI
import UniformTypeIdentifiers

// Small pieces shared by the three editors of the routing window.

struct RoutingCaption<Trailing: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing()
        }
        .foregroundStyle(.secondary)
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

/// A source's icon: the app's own, or a symbol for an input.
struct SourceIcon: View {
    let source: RoutingSource
    let transport: Transport?
    var size: CGFloat = 22

    var body: some View {
        Group {
            switch source.kind {
            case .app:
                Image(nsImage: AppIcons.icon(forBundle: source.reference))
                    .resizable()
                    .interpolation(.high)
            case .input:
                Image(systemName: transport.map(Symbols.input) ?? "mic.slash")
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

/// How loud a source goes into the device, with its meter.
struct SourceSlider: View {
    let routing: RoutingModel
    let device: VirtualDevice
    let source: RoutingSource

    var body: some View {
        ClearSlider(
            label: "\(source.name) level", valueText: RoutingPercent.text(source.volume),
            position: Binding(
                get: { Double(source.volume) }, set: { routing.dragSource(source.id, of: device.id, to: $0) }
            ),
            muted: source.muted, resetPosition: 1,
            meter: { routing.reading(of: source, in: device) },
            onEditingChanged: { routing.dragging($0, of: device.id) }
        )
    }
}

struct SourceMute: View {
    let routing: RoutingModel
    let device: VirtualDevice
    let source: RoutingSource

    var body: some View {
        MuteButton(
            name: source.name, symbol: source.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            muted: source.muted, size: 11, prominent: false
        ) { routing.changeSource(source.id, of: device.id) { $0.muted.toggle() } }
    }
}

enum RoutingPercent {
    static func text(_ volume: Float) -> String { "\(Int((volume * 100).rounded()))%" }
}

/// The menu that adds an app or an input to a device.
struct AddSourceMenu: View {
    let routing: RoutingModel
    let device: VirtualDevice

    var body: some View {
        Menu {
            Section("Apps") {
                ForEach(routing.apps) { app in
                    Button(app.name) { routing.addApp(app.id, name: app.name, to: device) }
                        .disabled(isSource(.app, app.id))
                }
                Button("Other App…", action: chooseApp)
            }
            Section("Inputs") {
                ForEach(routing.inputs) { input in
                    Button(input.name) { routing.addInput(input, to: device) }
                        .disabled(isSource(.input, input.uid))
                }
            }
        } label: {
            Label("Add Source", systemImage: "plus")
        }
        .fixedSize()
        .controlSize(.small)
    }

    private func isSource(_ kind: RoutingSource.Kind, _ reference: String) -> Bool {
        device.sources.contains { $0.kind == kind && $0.reference == reference }
    }

    /// An app that has not made a sound yet is not in the mixer.
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        panel.message = "Choose an app to send into “\(device.name)”."
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              id != Bundle.main.bundleIdentifier else { return }
        routing.addApp(id, name: InstalledApps.name(of: url), to: device)
    }
}
