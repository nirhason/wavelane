import AudioEngine
import CoreGraphics

enum MediaKeyAction: Equatable {
    case volumeUp(fine: Bool)
    case volumeDown(fine: Bool)
    case mute
}

/// The keyboard's volume keys do not arrive as ordinary key events. They are
/// "system defined" events of subtype 8 that pack everything into one number.
enum MediaKeyDecoder {
    static let systemDefinedEventType: UInt32 = 14
    static let mediaKeySubtype: Int16 = 8

    /// `data1` of a system-defined event of subtype 8.
    static func decode(data1: Int, flags: CGEventFlags) -> MediaKeyAction? {
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0xFF00) >> 8
        guard keyState == 0xA else { return nil }          // 0xA is down (and repeat), 0xB is up
        let fine = flags.contains(.maskShift) && flags.contains(.maskAlternate)
        switch keyCode {
        case 0: return .volumeUp(fine: fine)
        case 1: return .volumeDown(fine: fine)
        case 7: return .mute
        default: return nil
        }
    }
}

enum MediaKeyPolicy {
    /// We take the volume keys only when we are the volume control and it
    /// works. In every other case macOS must keep handling them itself.
    static func shouldIntercept(_ snapshot: EngineSnapshot) -> Bool {
        guard snapshot.superVolumeKeysEnabled, snapshot.output.control == .software,
              snapshot.capturePermission != .denied, snapshot.capturePermission != .requesting else { return false }
        if case .quarantined = snapshot.softwareVolumeStatus { return false }
        return true
    }

    static func command(for action: MediaKeyAction) -> EngineCommand {
        switch action {
        case let .volumeUp(fine): .stepOutputLevel(1, fine: fine)
        case let .volumeDown(fine): .stepOutputLevel(-1, fine: fine)
        case .mute: .toggleOutputMute
        }
    }
}
