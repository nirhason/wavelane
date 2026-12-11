import Foundation
import os

/// The app's own record of what the control plane did and why, in the
/// system log. Events only: never audio, never what is playing.
///
/// Ordinary lines are written as notices, not info: macOS keeps info lines
/// in memory only and drops them within hours, so a run could not be read
/// back the next morning. All of it is a few lines a minute at most.
///
/// Read it with Console, or:
/// `log show --last 1h --predicate 'subsystem == "<bundle id>"'`
enum Log {
    static let subsystem = Bundle.main.bundleIdentifier ?? "AudioEngine"
    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let sessions = Logger(subsystem: subsystem, category: "sessions")
    static let watchdog = Logger(subsystem: subsystem, category: "watchdog")
}
