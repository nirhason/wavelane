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
/// depends on a key made once per installation and kept in the app's own
/// preferences, never in the log: a hardware address has few enough possible
/// values that a plain hash of one could be found again by trying them all.
/// Four bytes are plenty to tell a handful of devices apart.
///
/// To find a device's tag on the Mac the log came from:
/// `defaults read <bundle id> LogTagKey` gives the key in hex, then
/// `printf %s "<uid>" | openssl dgst -sha256 -mac HMAC -macopt hexkey:<key> | tail -c 65 | cut -c1-8`.
///
/// Read it with Console, or:
/// `log show --last 1h --predicate 'subsystem == "<bundle id>"'`
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "AudioEngine"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let watchdog = Logger(subsystem: subsystem, category: "watchdog")

    /// The key this installation's tags depend on.
    static let installKey = tagKey(in: .standard)

    /// Reads the key from the preferences, making and storing it the first time.
    static func tagKey(in defaults: UserDefaults) -> SymmetricKey {
        let name = "LogTagKey"
        if let stored = defaults.data(forKey: name), stored.count == 32 { return SymmetricKey(data: stored) }
        let key = SymmetricKey(size: .bits256)
        defaults.set(key.withUnsafeBytes { Data($0) }, forKey: name)
        return key
    }

    /// A short name for a device, the same every time on this installation,
    /// that cannot be turned back into the identifier without the key.
    static func tag(_ uid: String, key: SymmetricKey = installKey) -> String {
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
