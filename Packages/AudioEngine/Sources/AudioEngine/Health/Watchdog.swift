/// Checks every running session twice a second and applies the policy.
/// It only observes and asks the reconciler to act; the thresholds live in
/// `WatchdogPolicy`.
actor Watchdog {
    private struct Track {
        var callbacks: UInt64
        var lastAdvance: ContinuousClock.Instant
        var lastSound: ContinuousClock.Instant
    }

    private let reconciler: Reconciler
    private let otherAudioRunning: @Sendable () -> Bool
    private let now: @Sendable () -> ContinuousClock.Instant
    private let policy: @Sendable (WatchdogObservation) -> WatchdogAction

    private var tracks: [String: Track] = [:]
    private var rebuilds: [String: [ContinuousClock.Instant]] = [:]

    init(
        reconciler: Reconciler,
        otherAudioRunning: @escaping @Sendable () -> Bool,
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        policy: @escaping @Sendable (WatchdogObservation) -> WatchdogAction = WatchdogPolicy.action(for:)
    ) {
        self.reconciler = reconciler
        self.otherAudioRunning = otherAudioRunning
        self.now = now
        self.policy = policy
    }

    /// Returns what each running session reported, so the caller does not
    /// have to read health a second time (peaks reset on every read).
    @discardableResult
    func tick() async -> [String: SessionHealth] {
        let sessions = await reconciler.running
        guard !sessions.isEmpty else {
            tracks.removeAll()
            return [:]
        }
        let moment = now()
        let audioExpected = otherAudioRunning()
        let identities = Set(sessions.map(\.spec.identity))
        tracks = tracks.filter { identities.contains($0.key) }
        var observed: [String: SessionHealth] = [:]

        for session in sessions {
            let identity = session.spec.identity
            let health = session.health()
            observed[identity] = health
            var track = tracks[identity] ?? Track(callbacks: health.callbacks, lastAdvance: moment, lastSound: moment)
            // With tap auto-start, IO idles until something plays: no callbacks
            // while nothing plays is healthy, not a stall.
            if health.callbacks != track.callbacks || !audioExpected { track.lastAdvance = moment }
            if health.inputPeak > 0 || !audioExpected { track.lastSound = moment }
            track.callbacks = health.callbacks
            tracks[identity] = track

            let recent = (rebuilds[identity] ?? []).filter { $0.duration(to: moment) < .seconds(60) }
            rebuilds[identity] = recent
            let observation = WatchdogObservation(
                secondsSinceCallbacksAdvanced: track.lastAdvance.duration(to: moment).seconds,
                secondsSilentWhileAudioExpected: audioExpected ? track.lastSound.duration(to: moment).seconds : 0,
                rebuildsInLastMinute: recent.count
            )

            switch policy(observation) {
            case .none:
                break
            case .rebuild:
                rebuilds[identity] = recent + [moment]
                // The fresh session starts with a fresh grace period.
                tracks[identity] = Track(callbacks: 0, lastAdvance: moment, lastSound: moment)
                await reconciler.rebuild(identity: identity)
            case .quarantine:
                tracks[identity] = nil
                await reconciler.quarantine(identity: identity, reason: "The audio session stopped responding repeatedly.")
            }
        }
        return observed
    }
}

extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
