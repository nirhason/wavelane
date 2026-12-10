import Foundation
import os

/// The app's own record of what the control plane did and why, in the
/// system log. Events only: never audio, never what is playing.
///
/// Read it with Console, or:
/// `log show --last 1h --info --predicate 'subsystem == "<bundle id>"'`
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "AudioEngine"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let watchdog = Logger(subsystem: subsystem, category: "watchdog")
}
