/// Who is playing, and where: what the watchdog needs to tell a session that
/// is rightly idle from one that has stopped working.
struct PlaybackFacts: Sendable, Equatable {
    /// Every process that is playing now, this app's own left out, with the
    /// devices it plays to.
    var playing: [Int32: Set<DeviceUID>]

    init(playing: [Int32: Set<DeviceUID>]) {
        self.playing = playing
    }

    init(processes: [AudioProcess], ownPID: Int32) {
        playing = processes.reduce(into: [:]) { result, process in
            if process.isPlaying, process.pid != ownPID { result[process.pid] = process.outputDevices }
        }
    }

    /// Whether this session should be receiving audio right now.
    func audioExpected(for spec: SessionSpec) -> Bool {
        switch spec.kind {
        case .deviceVolume:
            // Only audio headed for this session's own device counts, and
            // only from apps it still taps: the ones with a strip of their
            // own were taken out of its tap.
            let leftOut = Set(spec.processes)
            return playing.contains { !leftOut.contains($0.key) && $0.value.contains(spec.deviceUID) }
        case .app:
            return spec.processes.contains { playing[$0] != nil }
        case .meter:
            // It only listens. If it hears nothing the meter shows nothing;
            // rebuilding it could not make anything better.
            return false
        }
    }
}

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
    private let facts: @Sendable () -> PlaybackFacts
    /// The identities the latest `tick()` rebuilt.
    private(set) var rebuiltInLastTick: [String] = []
    private let now: @Sendable () -> ContinuousClock.Instant
    private let policy: @Sendable (WatchdogObservation) -> WatchdogAction

    private var tracks: [String: Track] = [:]
    private var rebuilds: [String: [ContinuousClock.Instant]] = [:]
    /// Rebuilds since the session last captured sound, and when the latest was.
    private var sinceSound: [String: (count: Int, latest: ContinuousClock.Instant)] = [:]

    init(
        reconciler: Reconciler,
        facts: @escaping @Sendable () -> PlaybackFacts,
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        policy: @escaping @Sendable (WatchdogObservation) -> WatchdogAction = WatchdogPolicy.action(for:)
    ) {
        self.reconciler = reconciler
        self.facts = facts
        self.now = now
        self.policy = policy
    }

    /// Returns what each running session reported, so the caller does not
    /// have to read health a second time (peaks reset on every read).
    @discardableResult
    func tick() async -> [String: SessionHealth] {
        rebuiltInLastTick = []
        let sessions = await reconciler.running
        guard !sessions.isEmpty else {
            tracks.removeAll()
            sinceSound.removeAll()
            return [:]
        }
        let moment = now()
        let playback = facts()
        let identities = Set(sessions.map(\.spec.identity))
        tracks = tracks.filter { identities.contains($0.key) }
        sinceSound = sinceSound.filter { identities.contains($0.key) }
        var observed: [String: SessionHealth] = [:]

        for session in sessions {
            let identity = session.spec.identity
            // A session with nothing to hear is idle, whatever plays elsewhere.
            let audioExpected = playback.audioExpected(for: session.spec)
            let health = session.health()
            observed[identity] = health
            var track = tracks[identity] ?? Track(callbacks: health.callbacks, lastAdvance: moment, lastSound: moment)
            // With tap auto-start, IO idles until something plays: no callbacks
            // while nothing plays is healthy, not a stall.
            if health.callbacks != track.callbacks || !audioExpected { track.lastAdvance = moment }
            if health.inputPeak > 0 || !audioExpected { track.lastSound = moment }
            track.callbacks = health.callbacks
            tracks[identity] = track
            if health.inputPeak > 0 { sinceSound[identity] = nil }

            let recent = (rebuilds[identity] ?? []).filter { $0.duration(to: moment) < .seconds(60) }
            rebuilds[identity] = recent
            let observation = WatchdogObservation(
                secondsSinceCallbacksAdvanced: track.lastAdvance.duration(to: moment).seconds,
                secondsSilentWhileAudioExpected: audioExpected ? track.lastSound.duration(to: moment).seconds : 0,
                rebuildsInLastMinute: recent.count,
                rebuildsSinceSound: sinceSound[identity]?.count ?? 0,
                secondsSinceLastRebuild: sinceSound[identity].map { $0.latest.duration(to: moment).seconds } ?? .infinity
            )

            switch policy(observation) {
            case .none:
                break
            case .rebuild:
                Log.watchdog.error("rebuild \(Log.name(ofSession: identity), privacy: .public): no callbacks for \(observation.secondsSinceCallbacksAdvanced) s, silent for \(observation.secondsSilentWhileAudioExpected) s, \(recent.count) rebuild(s) in the last minute")
                rebuilds[identity] = recent + [moment]
                sinceSound[identity] = ((sinceSound[identity]?.count ?? 0) + 1, moment)
                rebuiltInLastTick.append(identity)
                // The fresh session starts with a fresh grace period.
                tracks[identity] = Track(callbacks: 0, lastAdvance: moment, lastSound: moment)
                await reconciler.rebuild(identity: identity)
            case .quarantine:
                Log.watchdog.error("quarantine \(Log.name(ofSession: identity), privacy: .public): no callbacks for \(observation.secondsSinceCallbacksAdvanced) s after \(recent.count) rebuilds")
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
