import Foundation

/// How many times the audio service has restarted while this app ran.
///
/// Every Core Audio object belongs to the service it was made under; after a
/// restart its number means nothing, or something else. What holds such
/// numbers notes the epoch it got them in, and can tell at any moment
/// whether they are still good, however late the news reaches the engine.
enum ServiceEpoch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0

    static var current: Int { lock.withLock { count } }
    static func advance() { lock.withLock { count += 1 } }
}
