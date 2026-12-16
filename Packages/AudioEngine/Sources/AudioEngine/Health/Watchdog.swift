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
        case .mirror:
            let leftOut = Set(spec.processes)
            return playing.contains { playing in
                !leftOut.contains(playing.key) && spec.sourceUID.map(playing.value.contains) ?? false
            }
        case .feed where spec.routing?.inputUID != nil, .monitor:
            // A microphone that is switched off and a device nobody plays
            // into are silent, and rightly so.
            return false
        case .app, .appCopy, .feed:
            return spec.processes.contains { playing[$0] != nil }
        case .meter:
            // It only listens. If it hears nothing the meter shows nothing;
            // rebuilding it could not make anything better.
            return false
        }
    }
}

extension PlaybackFacts {
    /// Whether the audio thread should be turning, sound or no sound. A tap
    /// waits for something to play; a session that reads an input does not.
    func turningExpected(for spec: SessionSpec) -> Bool {
        spec.routing?.inputUID != nil || audioExpected(for: spec)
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
        /// Whether this session, since it was built, has captured anything.
        var hasCapturedSound = false
        /// Whether the permission was checked in this stretch of silence.
        var checkedPermission = false
    }

    private let reconciler: Reconciler
    private let facts: @Sendable () -> PlaybackFacts
    /// The identities the latest `tick()` rebuilt.
    private(set) var rebuiltInLastTick: [String] = []
    /// Whether the latest `tick()` rebuilt or gave up on anything.
    private(set) var actedInLastTick = false
    /// Whether the latest `tick()` saw a silence that a permission taken
    /// away would explain, and that has not been looked into yet.
    private(set) var wantsPermissionCheck = false
    /// Whether some session is silent now although an app is playing to it.
    private(set) var hearsNothing = false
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

    /// Forgets how long anything has been silent or stalled: after sleep
    /// those times mean nothing, and every session is a new one.
    func startOver() {
        tracks.removeAll()
        rebuilds.removeAll()
        sinceSound.removeAll()
    }

    /// Returns what each running session reported, so the caller does not
    /// have to read health a second time (peaks reset on every read).
    @discardableResult
    func tick() async -> [String: SessionHealth] {
        rebuiltInLastTick = []
        actedInLastTick = false
        wantsPermissionCheck = false
        hearsNothing = false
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
            // The count only ever grows: a smaller one is another session,
            // built in the place of the one that was followed.
            if health.callbacks < track.callbacks {
                track = Track(callbacks: health.callbacks, lastAdvance: moment, lastSound: moment)
            }
            // With tap auto-start, IO idles until something plays: no callbacks
            // while nothing plays is healthy, not a stall.
            if health.callbacks != track.callbacks || !playback.turningExpected(for: session.spec) { track.lastAdvance = moment }
            if health.inputPeak > 0 || !audioExpected { track.lastSound = moment }
            track.callbacks = health.callbacks
            if health.inputPeak > 0 {
                track.hasCapturedSound = true
                track.checkedPermission = false
                sinceSound[identity] = nil
            }
            let silent = audioExpected ? track.lastSound.duration(to: moment).seconds : 0
            if silent > WatchdogPolicy.silenceSeconds { hearsNothing = true }
            if track.hasCapturedSound, !track.checkedPermission, silent > WatchdogPolicy.permissionCheckSeconds {
                track.checkedPermission = true
                wantsPermissionCheck = true
            }
            tracks[identity] = track

            let recent = (rebuilds[identity] ?? []).filter { $0.duration(to: moment) < .seconds(60) }
            rebuilds[identity] = recent
            let observation = WatchdogObservation(
                secondsSinceCallbacksAdvanced: track.lastAdvance.duration(to: moment).seconds,
                secondsSilentWhileAudioExpected: silent,
                rebuildsInLastMinute: recent.count,
                rebuildsSinceSound: sinceSound[identity]?.count ?? 0,
                secondsSinceLastRebuild: sinceSound[identity].map { $0.latest.duration(to: moment).seconds } ?? .infinity,
                hasCapturedSound: track.hasCapturedSound
            )

            switch policy(observation) {
            case .none:
                break
            case .rebuild:
                Log.watchdog.error("rebuild \(Log.name(ofSession: identity)): no callbacks for \(observation.secondsSinceCallbacksAdvanced) s, silent for \(observation.secondsSilentWhileAudioExpected) s, \(recent.count) rebuild(s) in the last minute")
                rebuilds[identity] = recent + [moment]
                let stalled = observation.secondsSinceCallbacksAdvanced > WatchdogPolicy.stallSeconds
                // A refused tap runs and delivers silence; it never stalls.
                if !stalled { wantsPermissionCheck = true }
                let weight = track.hasCapturedSound && !stalled ? WatchdogPolicy.provenSilenceRebuildWeight : 1
                sinceSound[identity] = ((sinceSound[identity]?.count ?? 0) + weight, moment)
                rebuiltInLastTick.append(identity)
                actedInLastTick = true
                // The fresh session starts with a fresh grace period.
                tracks[identity] = Track(callbacks: 0, lastAdvance: moment, lastSound: moment)
                await reconciler.rebuild(identity: identity)
            case .quarantine:
                Log.watchdog.error("quarantine \(Log.name(ofSession: identity)): no callbacks for \(observation.secondsSinceCallbacksAdvanced) s after \(recent.count) rebuilds")
                tracks[identity] = nil
                actedInLastTick = true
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
