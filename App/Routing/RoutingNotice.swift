import AppKit
import AudioEngine
import SwiftUI

/// What stands between the user and a working virtual device: one thing at a
/// time, the one to settle first.
enum RoutingNotice: Equatable {
    case safeMode, installDriver, restartForDriver, updateDriver, allowMicrophone, allowAudio, stopped

    static func choose(for snapshot: EngineSnapshot, device: VirtualDevice?) -> RoutingNotice? {
        // Nothing is known before the engine's first look.
        guard !snapshot.devices.isEmpty else { return nil }
        if snapshot.safeMode { return .safeMode }
        switch snapshot.driver {
        case .missing: return .installDriver
        case .notLoaded: return .restartForDriver
        case .outdated: return .updateDriver
        case .ready: break
        }
        guard let device, device.isOn, !(device.sources.isEmpty && device.monitors.isEmpty) else { return nil }
        if snapshot.microphonePermission == .denied { return .allowMicrophone }
        if snapshot.capturePermission == .denied { return .allowAudio }
        let keys = device.sources.map { MeterBoard.key(source: $0.id, into: device.uid) }
            + device.monitors.map { MeterBoard.key(listeningTo: device.id, on: $0.deviceUID) }
        return snapshot.routingStopped.isDisjoint(with: keys) ? nil : .stopped
    }

    var text: String {
        switch self {
        case .safeMode: "Safe Mode: no sound is touched, so nothing reaches the virtual devices."
        case .installDriver: "Virtual devices need Wavelane's audio driver. macOS asks for an administrator's password to install it, and sound pauses for about a second."
        case .restartForDriver: "The audio driver is installed, but macOS has not started it yet. Restart the Mac to finish."
        case .updateDriver: "The installed audio driver belongs to another version of Wavelane. Install the one that came with this version."
        case .allowMicrophone: "Wavelane may not use the microphone. macOS asks for this permission for anything that goes through a virtual device."
        case .allowAudio: "Wavelane may not hear other apps, so nothing reaches this device."
        case .stopped: "Part of this device stopped working."
        }
    }

    var action: String? {
        switch self {
        case .safeMode: "Turn Sound Control On"
        case .installDriver: "Install Driver…"
        case .updateDriver: "Update Driver…"
        case .allowMicrophone, .allowAudio: "Open System Settings"
        case .stopped: "Try Again"
        case .restartForDriver: nil
        }
    }
}

/// The packages that come inside the app. macOS's own installer opens them,
/// and it is the one to ask for a password.
enum DriverPackage: String {
    case install = "Install Wavelane Audio Driver"
    case remove = "Remove Wavelane Audio Driver"

    var url: URL? { Bundle.main.url(forResource: rawValue, withExtension: "pkg") }

    @MainActor func open() {
        if let url { NSWorkspace.shared.open(url) }
    }
}

struct RoutingNoticeView: View {
    let notice: RoutingNotice
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice == .installDriver ? "arrow.down.circle" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(notice == .installDriver ? AnyShapeStyle(Clear.accent) : AnyShapeStyle(Color.orange))
                .accessibilityHidden(true)
            Text(notice.text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action = notice.action {
                Button(action, action: onAction).controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 10))
    }
}
