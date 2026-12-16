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
    private var routing: [(key: String, session: any RunningSession)] = []

    init() {}

    func set(_ sessions: [any RunningSession]) {
        // What plays on a second output is metered where it plays first.
        let fresh = sessions.filter { !$0.spec.kind.isRouting && $0.spec.kind != .appCopy && $0.spec.kind != .mirror }.map { (key: $0.spec.appID ?? Self.outputKey, session: $0) }
        let carried = sessions.filter { $0.spec.kind.isRouting }.map { (key: $0.spec.subject, session: $0) }
        lock.withLock {
            sources = fresh
            routing = carried
        }
    }

    /// The key of a source of a virtual device in `readRouting`.
    public static func key(source: String, into device: DeviceUID) -> String {
        "\(SessionSpec.Kind.feed.rawValue):\(source)>\(device)"
    }

    /// The same for an output a virtual device is listened to on.
    public static func key(listeningTo device: String, on output: DeviceUID) -> String {
        "\(SessionSpec.Kind.monitor.rawValue):\(device)>\(output)"
    }

    /// The level of every session of the virtual devices since the previous
    /// read. One reader only, and not the reader of `read()`: the panel and
    /// the routing window may be open together.
    public func readRouting() -> [String: MeterLevel] {
        let current = lock.withLock { routing }
        return current.reduce(into: [:]) { $0[$1.key] = $1.session.meter() }
    }

    /// The level of every running session since the previous read, by app
    /// bundle identifier. One reader only: reading resets the peaks.
    public func read() -> [String: MeterLevel] {
        let current = lock.withLock { sources }
        return current.reduce(into: [:]) { $0[$1.key] = $1.session.meter() }
    }
}
