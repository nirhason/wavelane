/// Who each process is, as far as is known.
///
/// Finding out is not free and the answer does not change while a process
/// lives, so an answer is kept. "Nobody could tell" is different: a process
/// that has only just started may not be known to the system yet, and keeping
/// that answer would leave it without its app for as long as it lives. It is
/// asked about a few more times before it is believed.
struct IdentityCache {
    static let asksBeforeUnknownIsBelieved = 5

    private var entries: [Int32: (identity: ProcessIdentity, asks: Int)] = [:]

    /// The answer, if there is no need to ask again.
    func settled(_ pid: Int32) -> ProcessIdentity? {
        guard let entry = entries[pid] else { return nil }
        let known = entry.identity.isApp || entry.identity.owner != nil
        return known || entry.asks >= Self.asksBeforeUnknownIsBelieved ? entry.identity : nil
    }

    mutating func learn(_ identity: ProcessIdentity, about pid: Int32) {
        entries[pid] = (identity, (entries[pid]?.asks ?? 0) + 1)
    }

    /// Forgets every process that is gone: its number may be given to another.
    mutating func keep(only alive: Set<Int32>) {
        entries = entries.filter { alive.contains($0.key) }
    }
}
