import AudioEngine
import CoreGraphics

enum MediaKeyAction: Equatable {
    case volumeUp(fine: Bool)
    case volumeDown(fine: Bool)
    case mute
    /// On to the next thing the keys can control, or back to the one before.
    case nextTarget, previousTarget
    /// The same three for the app that is playing, whatever the keys control.
    case playingApp(VolumeKey)
    case togglePanel
}

/// The keyboard's volume keys do not arrive as ordinary key events. They are
/// "system defined" events of subtype 8 that pack everything into one number.
enum MediaKeyDecoder {
    static let systemDefinedEventType: UInt32 = 14
    static let mediaKeySubtype: Int16 = 8

    /// `data1` of a system-defined event of subtype 8.
    static func decode(data1: Int) -> VolumeKey? {
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0xFF00) >> 8
        guard keyState == 0xA else { return nil }          // 0xA is down (and repeat), 0xB is up
        switch keyCode {
        case 0: return .up
        case 1: return .down
        case 7: return .mute
        default: return nil
        }
    }
}

enum MediaKeyPolicy {
    /// We take the volume keys when pressing one does something, so that
    /// what they control can be chosen from our display. In every other case
    /// macOS must keep handling them itself.
    static func shouldIntercept(
        _ snapshot: EngineSnapshot, target: VolumeKeyTarget = .mainOutput, action: MediaKeyAction = .mute
    ) -> Bool {
        // Has nothing to do with what the sound is like now.
        if action == .togglePanel { return true }
        guard snapshot.superVolumeKeysEnabled, !snapshot.safeMode else { return false }
        // Choosing works even where the output in use has no volume.
        switch action {
        case .nextTarget, .previousTarget, .playingApp: return true
        case .volumeUp, .volumeDown, .mute, .togglePanel: break
        }
        // Anything else is a target only while it can be controlled.
        guard target == .mainOutput else { return true }
        switch snapshot.output.control {
        case .hardware: return true
        case .unavailable: return false
        case .software:
            guard snapshot.capturePermission != .denied, snapshot.capturePermission != .requesting else { return false }
            if case .quarantined = snapshot.softwareVolumeStatus { return false }
            return true
        }
    }

    /// Nil for what is not a change to the target itself.
    static func command(
        for action: MediaKeyAction, target: VolumeKeyTarget = .mainOutput, in snapshot: EngineSnapshot
    ) -> EngineCommand? {
        let steps: (count: Int, fine: Bool)?
        switch action {
        case let .volumeUp(fine): steps = (1, fine)
        case let .volumeDown(fine): steps = (-1, fine)
        case .mute: steps = nil
        case .nextTarget, .previousTarget, .playingApp, .togglePanel: return nil
        }
        switch target {
        case .mainOutput:
            return steps.map { .stepOutputLevel($0.count, fine: $0.fine) } ?? .toggleOutputMute
        case let .output(uid):
            return steps.map { .stepVolume(of: uid, $0.count, fine: $0.fine) } ?? .toggleMute(of: uid)
        case let .app(id):
            let now = VolumeKeys.reading(of: target, in: snapshot)
            return steps.map { .setAppVolume(id, VolumeKeys.stepped(now.level, by: $0.count, fine: $0.fine)) }
                ?? .setAppMuted(id, !now.muted)
        }
    }
}
