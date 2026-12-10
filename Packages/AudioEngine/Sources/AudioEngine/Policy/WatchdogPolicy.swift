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

    public init(secondsSinceCallbacksAdvanced: Double, secondsSilentWhileAudioExpected: Double, rebuildsInLastMinute: Int) {
        self.secondsSinceCallbacksAdvanced = secondsSinceCallbacksAdvanced
        self.secondsSilentWhileAudioExpected = secondsSilentWhileAudioExpected
        self.rebuildsInLastMinute = rebuildsInLastMinute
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
/// already been tried three times in the last minute. Silence over 5 s →
/// one rebuild, then leave it alone for a minute; silence never quarantines.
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

    public static func action(for observation: WatchdogObservation) -> WatchdogAction {
        if observation.secondsSinceCallbacksAdvanced > stallSeconds {
            return observation.rebuildsInLastMinute >= rebuildLimit ? .quarantine : .rebuild
        }
        if observation.secondsSilentWhileAudioExpected > silenceSeconds, observation.rebuildsInLastMinute == 0 {
            return .rebuild
        }
        return .none
    }
}
