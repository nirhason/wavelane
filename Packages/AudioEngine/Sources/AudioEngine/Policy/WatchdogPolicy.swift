import Foundation

/// What the watchdog saw for one session at one check (it checks twice a second).
public struct WatchdogObservation: Sendable, Equatable {
    /// Time since the session's audio callback last ran, counted only while
    /// some other app is playing. A healthy session stays near zero.
    public var secondsSinceCallbacksAdvanced: Double
    /// Time the session has captured pure silence although another app is
    /// playing. Zero while nothing is playing.
    public var secondsSilentWhileAudioExpected: Double
    /// How many times the watchdog already rebuilt this session in the last
    /// 60 seconds.
    public var rebuildsInLastMinute: Int
    /// Rebuilds since the session last captured any sound at all.
    public var rebuildsSinceSound: Int
    /// Time since the latest rebuild; infinite if there was none.
    public var secondsSinceLastRebuild: Double
    /// Whether the session has captured any sound since it was built: then
    /// its tap is known to work.
    public var hasCapturedSound: Bool

    public init(
        secondsSinceCallbacksAdvanced: Double, secondsSilentWhileAudioExpected: Double, rebuildsInLastMinute: Int,
        rebuildsSinceSound: Int = 0, secondsSinceLastRebuild: Double = .infinity, hasCapturedSound: Bool = false
    ) {
        self.hasCapturedSound = hasCapturedSound
        self.secondsSinceCallbacksAdvanced = secondsSinceCallbacksAdvanced
        self.secondsSilentWhileAudioExpected = secondsSilentWhileAudioExpected
        self.rebuildsInLastMinute = rebuildsInLastMinute
        self.rebuildsSinceSound = rebuildsSinceSound
        self.secondsSinceLastRebuild = secondsSinceLastRebuild
    }
}

public enum WatchdogAction: Sendable, Equatable {
    case none
    /// Tear the session down and build it again (a dropout of roughly 30–100 ms).
    case rebuild
    /// Give up on the session: audio plays untouched at full level and the
    /// row shows a warning until the user retries.
    case quarantine
}

/// When a sick session is rebuilt, and when we give up on it.
///
/// Two different sicknesses:
/// - **Stall**: the callback stopped running. Nothing legitimate looks like
///   this while audio plays, so a short threshold is safe.
/// - **Silence**: the callback runs but the tap delivers only zeros (a known
///   system bug). The catch: silence is often real. A paused video, the gap
///   between two songs and an app that keeps its audio open while idle all
///   look exactly the same. A rebuild during real silence costs a short
///   dropout if sound resumes at that moment.
///
/// **Chosen:** stall over 1 s → rebuild, and quarantine once that has
/// already been tried three times in the last minute. Silence never
/// quarantines, and what it means depends on the session:
/// - One that has captured nothing since it was built may have a tap that
///   never worked: one rebuild after 5 s. If the silence goes on, the next
///   rebuild waits a minute, the one after two, then four, up to half an hour.
/// - One that has captured sound has a tap that works, so the silence is
///   almost surely real: it is left alone for 10 minutes, rebuilt once in
///   case it is not, and after that every half hour at most.
///
/// Both are there because real silence is common: an app that keeps its
/// audio open while paused looked like a sick tap once a minute for as long
/// as it stayed paused (seen 2026-12-10), and then, with the wait starting
/// over after every sound, at each pause of the day: 49 rebuilds in five
/// hours, none of them for a fault (seen 2026-12-16). Every rebuild restarts
/// capture, which the system treats like the start of a call.
///
/// The silence threshold is 5 s rather than the design's 2 s on purpose: the
/// gap between two songs is 2–4 s, and a rebuild inside it would put its
/// dropout (and a moment of un-attenuated audio) exactly where the next song
/// starts. The price is that the rare "tap delivers zeros" bug costs 5 s of
/// silence instead of 2 before it heals itself.
public enum WatchdogPolicy {
    public static let stallSeconds = 1.0
    public static let silenceSeconds = 5.0
    public static let rebuildLimit = 3
    /// How long a session that is known to work may be silent.
    public static let provenSilenceSeconds = 600.0
    /// How long it may be silent before the permission is checked: taken
    /// away while running, it looks just like this (spike 13).
    public static let permissionCheckSeconds = 30.0
    /// What the rebuild of a session that was known to work counts for, so
    /// that the next one waits the full half hour.
    public static let provenSilenceRebuildWeight = 6

    public static func action(for observation: WatchdogObservation) -> WatchdogAction {
        if observation.secondsSinceCallbacksAdvanced > stallSeconds {
            return observation.rebuildsInLastMinute >= rebuildLimit ? .quarantine : .rebuild
        }
        if observation.hasCapturedSound {
            return observation.secondsSilentWhileAudioExpected > provenSilenceSeconds ? .rebuild : .none
        }
        if observation.secondsSilentWhileAudioExpected > silenceSeconds, observation.rebuildsInLastMinute == 0,
           observation.secondsSinceLastRebuild >= silenceWait(afterRebuilds: observation.rebuildsSinceSound) {
            return .rebuild
        }
        return .none
    }

    /// How long lasting silence is left alone after that many rebuilds did
    /// not bring sound back: 1, 2, 4, 8, 16 and then 30 minutes.
    public static func silenceWait(afterRebuilds count: Int) -> Double {
        guard count > 0 else { return 0 }
        return min(60 * pow(2, Double(min(count, 10) - 1)), 1800)
    }
}
