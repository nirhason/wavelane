public enum SessionStatus: Sendable, Equatable {
    case inactive
    case running
    /// Wanted, not running yet, will be tried again.
    case recovering
    /// Failed repeatedly; left alone until the user or a restart retries it.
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

    private let builder: any SessionBuilding
    private let now: @Sendable () -> ContinuousClock.Instant

    private var live: [String: any RunningSession] = [:]
    private var order: [String] = []
    /// The latest spec asked for, per identity; what `rebuild` builds from.
    private var wanted: [String: SessionSpec] = [:]
    private var failures: [String: [ContinuousClock.Instant]] = [:]
    private var quarantined: [String: String] = [:]

    init(builder: any SessionBuilding, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.builder = builder
        self.now = now
    }

    var running: [any RunningSession] { order.compactMap { live[$0] } }

    func status(of identity: String) -> SessionStatus {
        if live[identity] != nil { return .running }
        if let reason = quarantined[identity] { return .quarantined(reason: reason) }
        return wanted[identity] != nil ? .recovering : .inactive
    }

    @discardableResult
    func reconcile(_ desired: [SessionSpec]) async -> [BuildFailure] {
        let previous = wanted
        wanted = Dictionary(desired.map { ($0.identity, $0) }, uniquingKeysWith: { _, latest in latest })
        for identity in order where wanted[identity] == nil {
            await stopSession(identity)
        }

        var result: [BuildFailure] = []
        for spec in desired {
            let identity = spec.identity
            if let session = live[identity] {
                if previous[identity] != spec { session.setGain(spec.gain) }
            } else if quarantined[identity] == nil, let failure = await build(spec) {
                result.append(failure)
            }
        }
        return result
    }

    /// Stops the session and builds it again from its latest spec. Tries even
    /// a quarantined identity; success lifts the quarantine.
    @discardableResult
    func rebuild(identity: String) async -> BuildFailure? {
        guard let spec = wanted[identity] else { return nil }
        await stopSession(identity)
        let failure = await build(spec)
        if failure == nil { quarantined[identity] = nil }
        return failure
    }

    func quarantine(identity: String, reason: String) async {
        await stopSession(identity)
        quarantined[identity] = reason
    }

    /// Stops everything and forgets failures and quarantines: a clean slate
    /// for after sleep or an audio-service restart.
    func stopAll() async {
        let sessions = running
        live.removeAll()
        order.removeAll()
        wanted.removeAll()
        failures.removeAll()
        quarantined.removeAll()
        for session in sessions { await session.stop() }
    }

    private func stopSession(_ identity: String) async {
        guard let session = live.removeValue(forKey: identity) else { return }
        order.removeAll { $0 == identity }
        await session.stop()
    }

    private func build(_ spec: SessionSpec) async -> BuildFailure? {
        let identity = spec.identity
        do {
            let session = try await builder.makeSession(spec)
            live[identity] = session
            order.append(identity)
            failures[identity] = nil
            return nil
        } catch {
            let moment = now()
            var recent = (failures[identity] ?? []).filter { $0.duration(to: moment) < Self.failureWindow }
            recent.append(moment)
            failures[identity] = recent
            if recent.count >= Self.failureLimit { quarantined[identity] = "\(error)" }
            return BuildFailure(identity: identity, error: error)
        }
    }
}
