import Foundation

/// Where the panel reads its level meters from, thirty times a second.
///
/// It goes around the engine on purpose: a meter that waited its turn behind
/// commands and device events would stutter. Reading a session's meter is
/// lock-free on the audio side and safe from any thread; a session that has
/// been stopped simply reads as silent.
public final class MeterBoard: @unchecked Sendable {
    /// The key of the output's own session, when software volume runs.
    public static let outputKey = "output"

    private let lock = NSLock()
    private var sources: [(key: String, session: any RunningSession)] = []

    init() {}

    func set(_ sessions: [any RunningSession]) {
        // What plays on a second output is metered where it plays first.
        let fresh = sessions.filter { $0.spec.kind != .appCopy && $0.spec.kind != .mirror }.map { (key: $0.spec.appID ?? Self.outputKey, session: $0) }
        lock.withLock { sources = fresh }
    }

    /// The level of every running session since the previous read, by app
    /// bundle identifier. One reader only: reading resets the peaks.
    public func read() -> [String: MeterLevel] {
        let current = lock.withLock { sources }
        return current.reduce(into: [:]) { $0[$1.key] = $1.session.meter() }
    }
}
