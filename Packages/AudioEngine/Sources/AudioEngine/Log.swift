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
/// what is written here stays on disk and travels in a sysdiagnose. To find
/// a device's tag: `printf %s "<uid>" | shasum -a 256 | cut -c1-8`.
///
/// Read it with Console, or:
/// `log show --last 1h --predicate 'subsystem == "<bundle id>"'`
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "AudioEngine"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let watchdog = Logger(subsystem: subsystem, category: "watchdog")

    /// A short one-way name for a device, the same every time.
    static func tag(_ uid: String) -> String {
        let digest = SHA256.hash(data: Data(uid.utf8))
        return "dev-" + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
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
