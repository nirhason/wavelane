import AudioEngine
import SwiftUI

struct MixerView: View {
    let model: MixerModel
    var onHeightChange: (CGFloat) -> Void = { _ in }
    var onShowPermissions: () -> Void = {}

    private var snapshot: EngineSnapshot { model.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("System")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            EndpointRow(
                title: "Output", isInput: false,
                devices: model.outputDevices, selected: model.device(snapshot.output.deviceUID),
                state: snapshot.output,
                onSelect: { model.send(.selectDevice($0, role: .output)) },
                onLevel: { level, final in sendLevel(.setOutputLevel(level), key: "output", final: final) },
                onMute: { model.send(.setOutputMuted($0)) }
            )
            notice

            Divider()
            EndpointRow(
                title: "Input", isInput: true,
                devices: model.inputDevices, selected: model.device(snapshot.input.deviceUID),
                state: snapshot.input,
                onSelect: { model.send(.selectDevice($0, role: .input)) },
                onLevel: { level, final in sendLevel(.setInputLevel(level), key: "input", final: final) },
                onMute: { model.send(.setInputMuted($0)) }
            )

            Divider()
            EndpointRow(
                title: "Sound Effects", isInput: false,
                devices: model.outputDevices, selected: model.device(snapshot.systemOutputUID),
                state: nil,
                onSelect: { model.send(.selectDevice($0, role: .systemOutput)) }
            )

            Divider()
            footer
        }
        .padding(Glass.contentPadding)
        .frame(width: Glass.panelWidth)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
    }

    private func sendLevel(_ command: EngineCommand, key: String, final: Bool) {
        if final {
            model.flushThrottled()
            model.send(command)
        } else {
            model.sendThrottled(command, key: key)
        }
    }

    /// Why software volume is not working, with the one thing to do about it.
    @ViewBuilder private var notice: some View {
        if snapshot.output.control == .software {
            if snapshot.capturePermission == .denied {
                // The permissions window explains, links to System Settings,
                // and can check again once the setting was changed.
                NoticeRow(text: "Software volume needs audio access", action: "Permissions…", perform: onShowPermissions)
            } else if snapshot.capturePermission == .requesting {
                NoticeRow(text: "Waiting for audio access…")
            } else if case .quarantined = snapshot.softwareVolumeStatus {
                NoticeRow(text: "Software volume stopped responding", action: "Try Again") {
                    model.send(.retrySoftwareVolume)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Spacer()
            Menu {
                Button("Permissions…", action: onShowPermissions)
                Divider()
                Button("Quit \(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Wavelane")") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Settings")
        }
    }
}

private struct NoticeRow: View {
    let text: String
    var action: String?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action, action: perform)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
    }
}
