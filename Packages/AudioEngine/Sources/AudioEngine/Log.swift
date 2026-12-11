import CryptoKit
import Foundation
import os

/// The app's own record of what the control plane did and why, in the
/// system log. Events only: never audio, never what is playing.
///
/// Ordinary lines are written as notices, not info: macOS keeps info lines
/// in memory only and drops them within hours, so a run could not be read
/// back the next morning. All of it is a few lines a minute at most.
///
/// Devices are named by a tag, never by their identifier: an identifier can
/// be a hardware address (a Bluetooth headset's is its MAC address), and
/// what is written here stays on disk and travels in a sysdiagnose. A tag
/// depends on a key made afresh each time the app starts and held in memory
/// only: a hardware address has few enough possible values that a plain hash
/// of one could be found again by trying them all, and a key that is never
/// stored cannot be copied along with the log. So a device keeps its tag
/// for one run of the app and gets another in the next; which device a tag
/// is can be read from the run's own lines (the system output at the start,
/// the selections after it). Four bytes are plenty to tell a handful of
/// devices apart.
///
/// Read it with Console, or:
/// `log show --last 1h --predicate 'subsystem == "<bundle id>"'`
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "AudioEngine"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let watchdog = Logger(subsystem: subsystem, category: "watchdog")

    /// The key this run's tags depend on. Never stored, never logged.
    static let runKey = SymmetricKey(size: .bits256)

    /// A short name for a device, the same throughout this run of the app,
    /// that cannot be turned back into the identifier.
    static func tag(_ uid: String, key: SymmetricKey = runKey) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(uid.utf8), using: key)
        return "dev-" + code.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// A session's identity (`kind:device:rate`) with the device as its tag.
    /// The device identifier may itself contain colons; the kind and the
    /// rate never do.
    static func name(ofSession identity: String) -> String {
        let parts = identity.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3, let kind = parts.first, let rate = parts.last else { return tag(identity) }
        let uid = parts.dropFirst().dropLast().joined(separator: ":")
        return "\(kind):\(tag(uid)):\(rate)"
    }

    /// An error as text, with a device it names as that device's tag.
    static func describe(_ error: any Error) -> String {
        if case .deviceNotFound(let uid) = error as? SessionError { return "deviceNotFound(\(tag(uid)))" }
        return String(describing: error)
    }
}
