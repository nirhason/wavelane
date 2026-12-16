import AppKit

/// Tells the second press of a double-click from a first one, for controls
/// whose single press already does something (a slider follows the pointer
/// from the moment it is touched).
struct DoublePress {
    static let reach: CGFloat = 6

    private var last: (place: CGPoint, time: Date)?

    /// A press began. True when it is the second of two quick ones in the
    /// same place.
    mutating func began(at place: CGPoint, time: Date, interval: TimeInterval = NSEvent.doubleClickInterval) -> Bool {
        defer { last = nil }
        guard let last, time.timeIntervalSince(last.time) <= interval,
              hypot(place.x - last.place.x, place.y - last.place.y) <= Self.reach else {
            pending = (place, time)
            return false
        }
        pending = nil
        return true
    }

    /// The press ended. One that moved was a drag, and starts no double-click.
    mutating func ended(movedBy distance: CGFloat) {
        last = distance <= Self.reach ? pending : nil
        pending = nil
    }

    private var pending: (place: CGPoint, time: Date)?
}
