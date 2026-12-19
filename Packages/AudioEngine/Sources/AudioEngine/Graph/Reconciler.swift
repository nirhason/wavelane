public enum SessionStatus: Sendable, Equatable {
    case inactive
    case running
    /// Wanted, not running yet, will be tried again.
    case recovering
    /// Failed repeatedly; left alone for some minutes, or until the user
    /// retries it or the devices change.
    case quarantined(reason: String)
}

struct BuildFailure: Sendable {
    let identity: String
    let error: any Error
}

/// Makes the running sessions match a desired list. It never edits a live
/// session's structure: a spec with a new identity is a stop and a fresh build.
///
/// Callers run one operation at a time (the engine serialises them).
actor Reconciler {
    static let failureWindow: Duration = .seconds(60)
    static let failureLimit = 3
    /// How long to wait after the first and the second failed build.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3)]
    /// How long a session that kept failing is left alone before it is tried
    /// once more by itself; twice as long each time it fails again.
    static let firstQuarantine: Duration = .seconds(300)
    static let longestQuarantine: Duration = .seconds(3600)

    private struct Quarantine {
        var reason: String
        var retryAt: ContinuousClock.Instant
    }

    private let builder: any SessionBuilding
    private let now: @Sendable () -> ContinuousClock.Instant

    private var live: [String: any RunningSession] = [:]
    private var order: [String] = []
    /// The latest spec asked for, per identity; what `rebuild` builds from.
    private var wanted: [String: SessionSpec] = [:]
    private var failures: [String: [ContinuousClock.Instant]] = [:]
    private var quarantined: [String: Quarantine] = [:]
    /// How long the next quarantine of a session that already had one lasts.
    private var nextQuarantine: [String: Duration] = [:]
    private var nextAttempt: [String: ContinuousClock.Instant] = [:]

    init(builder: any SessionBuilding, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.builder = builder
        self.now = now
    }

    var running: [any RunningSession] { order.compactMap { live[$0] } }

    func status(of identity: String) -> SessionStatus {
        if live[identity] != nil { return .running }
        if let quarantine = quarantined[identity] { return .quarantined(reason: quarantine.reason) }
        return wanted[identity] != nil ? .recovering : .inactive
    }

    /// Whether a session in quarantine has waited long enough for the next
    /// `reconcile` to try it again.
    var quarantineIsOver: Bool { quarantined.keys.contains(where: attemptIsDue) }


    /// Order matters wherever sound passes from one session to another: an
    /// app between its own strip and the output's session (which mutes and
    /// re-renders everything else on a device with software volume), or any
    /// session to its replacement on a new device or at a new rate. The rule
    /// is overlap, never a gap: for an instant something may be rendered
    /// twice, but nothing the user turned down or muted is let through
    /// untouched, at full level.
    ///
    /// 1. New sessions are built, strips before output sessions. After each
    ///    one, running sessions get their new gain and process list; here an
    ///    output's tap lets go of the app whose strip now runs.
    /// 2. Sessions that are no longer wanted stop, a replaced one among
    ///    them. Before a strip goes, its output takes the app back.
    ///
    /// `firstTry`: the devices may still be settling and the caller comes
    /// back in a moment. A build that fails is then no mark against it, and
    /// a session that is no longer wanted goes only if another one has taken
    /// its place: the device may be whole again by then.
    @discardableResult
    func reconcile(_ desired: [SessionSpec], firstTry: Bool = false) async -> [BuildFailure] {
        wanted = Dictionary(desired.map { ($0.identity, $0) }, uniquingKeysWith: { _, latest in latest })
        // An identity that is no longer wanted gets a fresh start if it
        // comes back (the device was unplugged, or set to full level).
        failures = failures.filter { wanted[$0.key] != nil }
        quarantined = quarantined.filter { wanted[$0.key] != nil }
        nextQuarantine = nextQuarantine.filter { wanted[$0.key] != nil }
        nextAttempt = nextAttempt.filter { wanted[$0.key] != nil }

        var result: [BuildFailure] = []
        let strips = desired.filter { $0.kind != .deviceVolume }
        let outputs = desired.filter { $0.kind == .deviceVolume }
        for spec in strips + outputs {
            let identity = spec.identity
            guard live[identity] == nil, attemptIsDue(identity) else { continue }
            if let failure = await build(spec, countingFailure: !firstTry) {
                result.append(failure)
            } else {
                syncLive()
            }
        }
        syncLive()
        for identity in order where wanted[identity] == nil {
            if firstTry, !isReplaced(identity) { continue }
            await stopSession(identity)
        }
        return result
    }

    /// Whether a wanted session about the same thing is running.
    private func isReplaced(_ identity: String) -> Bool {
        guard let subject = live[identity]?.spec.subject else { return false }
        return live.contains { $0.key != identity && wanted[$0.key] != nil && $0.value.spec.subject == subject }
    }

    /// Stops every running session that does audio on one of these
    /// devices, whatever is wanted: the devices are about to change under
    /// them. They are built again by a later `reconcile`. Returns how many.
    @discardableResult
    func stopSessions(touching uids: Set<DeviceUID>) async -> Int {
        let doomed = order.filter { live[$0]?.spec.touches(uids) == true }
        for identity in doomed { await stopSession(identity) }
        return doomed.count
    }

    /// Whether a session runs that the latest `reconcile` did not ask for.
    var hasLeftovers: Bool { order.contains { wanted[$0] == nil } }

    /// Builds the session again from its latest spec, then stops the old
    /// one, which keeps doing whatever it still can until then. Tries even a
    /// quarantined identity; success lifts the quarantine.
    ///
    /// `keepingOldOnFailure`: the old session is not known to be sick, so if
    /// no new one can be built it stays rather than leave nothing at all.
    @discardableResult
    func rebuild(identity: String, keepingOldOnFailure: Bool = false) async -> BuildFailure? {
        guard let spec = wanted[identity] else { return nil }
        Log.sessions.notice("rebuilding \(Log.name(ofSession: identity))")
        let old = live[identity]
        let keepOld = old != nil && keepingOldOnFailure
        let failure = await build(spec, replacing: old != nil, countingFailure: !keepOld)
        if failure != nil, keepOld { return failure }
        if failure != nil, old != nil {
            live[identity] = nil
            order.removeAll { $0 == identity }
        }
        // After a failure, an output takes back the app of a strip that is gone.
        syncLive()
        if let old {
            await old.stop()
            Log.sessions.notice("stopped \(Log.name(ofSession: identity))")
        }
        return failure
    }

    func quarantine(identity: String, reason: String) async {
        Log.sessions.error("quarantined \(Log.name(ofSession: identity)): \(reason)")
        await stopSession(identity)
        setQuarantine(identity, reason: reason)
    }

    private func setQuarantine(_ identity: String, reason: String) {
        let wait = nextQuarantine[identity] ?? Self.firstQuarantine
        quarantined[identity] = Quarantine(reason: reason, retryAt: now().advanced(by: wait))
        nextQuarantine[identity] = min(wait * 2, Self.longestQuarantine)
        nextAttempt[identity] = nil
    }

    /// A clean slate for every session that is not running: after sleep, or
    /// a change of devices, what failed before says nothing, and each gets
    /// all its attempts again.
    func forgetFailures() {
        failures.removeAll()
        quarantined.removeAll()
        nextQuarantine.removeAll()
        nextAttempt.removeAll()
    }

    /// After the audio service restarted: every object ID a session from
    /// before holds is stale and may now name something else, so nothing is
    /// called on it. A session built since then is sound, and stays: let go
    /// of without being stopped, it would go on muting and playing for as
    /// long as the app runs, with nobody to turn it up or down.
    func abandonStale() {
        let stale = order.filter { live[$0]?.isStale == true }
        forgetFailures()
        Log.sessions.notice("abandoned \(stale.count) session(s) after an audio service restart")
        for identity in stale { live.removeValue(forKey: identity)?.abandon() }
        order.removeAll(where: stale.contains)
    }

    private func attemptIsDue(_ identity: String) -> Bool {
        if let quarantine = quarantined[identity] { return now() >= quarantine.retryAt }
        guard let due = nextAttempt[identity] else { return true }
        return now() >= due
    }

    /// What a session should be right now. An output's tap may only leave
    /// out the apps whose own strip is really running: an app whose strip
    /// failed to start, or was stopped, stays in the output's tap, or it
    /// would play at full level on an output the user turned down. That
    /// holds wherever the strip was to run: an app sent to another output
    /// still plays here for as long as nothing has taken it over.
    private func effective(_ spec: SessionSpec) -> SessionSpec {
        guard spec.kind == .deviceVolume, !spec.processes.isEmpty else { return spec }
        let unrendered = Set(
            wanted.values
                .filter { ($0.kind == .app || $0.routing?.mutes == true) && live[$0.identity] == nil }
                .flatMap(\.processes)
        )
        var copy = spec
        copy.processes.removeAll(where: unrendered.contains)
        return copy
    }

    /// Brings the gain and the process list of every running session up to
    /// date. Never a rebuild. Strips first: a helper process that has just
    /// appeared is taken by its app's strip before the output lets go of it.
    private func syncLive() {
        let strips = order.filter { live[$0]?.spec.kind != .deviceVolume }
        let outputs = order.filter { live[$0]?.spec.kind == .deviceVolume }
        for identity in strips + outputs {
            guard let session = live[identity], let spec = wanted[identity] else { continue }
            let target = effective(spec)
            let current = session.spec
            if current.gain != target.gain { session.setGain(target.gain) }
            if current.tone != target.tone { session.setTone(target.tone) }
            if current.outputTone != target.outputTone { session.setOutputTone(target.outputTone) }
            if current.correction != target.correction { session.setCorrection(target.correction) }
            if let routes = target.routing?.routes, current.routing?.routes != routes { session.setRoutes(routes) }
            if current.processes != target.processes { session.setProcesses(target.processes) }
        }
    }

    private func stopSession(_ identity: String) async {
        guard let session = live.removeValue(forKey: identity) else { return }
        order.removeAll { $0 == identity }
        // An output takes an app back before the app's strip goes quiet.
        syncLive()
        await session.stop()
        Log.sessions.notice("stopped \(Log.name(ofSession: identity))")
    }

    /// `replacing`: the identity is running and the new session takes its place.
    private func build(
        _ spec: SessionSpec, replacing: Bool = false, countingFailure: Bool = true
    ) async -> BuildFailure? {
        let identity = spec.identity
        do {
            let session = try await builder.makeSession(effective(spec))
            live[identity] = session
            if !replacing { order.append(identity) }
            failures[identity] = nil
            nextAttempt[identity] = nil
            quarantined[identity] = nil
            Log.sessions.notice("started \(Log.name(ofSession: identity)) at gain \(spec.gain)")
            return nil
        } catch {
            guard countingFailure else {
                Log.sessions.notice("could not start \(Log.name(ofSession: identity)) yet: \(Log.describe(error))")
                return BuildFailure(identity: identity, error: error)
            }
            let moment = now()
            var recent = (failures[identity] ?? []).filter { $0.duration(to: moment) < Self.failureWindow }
            recent.append(moment)
            failures[identity] = recent
            if recent.count >= Self.failureLimit || quarantined[identity] != nil {
                setQuarantine(identity, reason: "\(error)")
            } else {
                nextAttempt[identity] = moment.advanced(by: Self.retryDelays[min(recent.count, Self.retryDelays.count) - 1])
            }
            Log.sessions.error("could not start \(Log.name(ofSession: identity)) (failure \(recent.count) in the last minute): \(Log.describe(error))")
            return BuildFailure(identity: identity, error: error)
        }
    }
}
