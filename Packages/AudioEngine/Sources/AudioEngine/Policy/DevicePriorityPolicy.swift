/// Which output to switch to when outputs come and go.
///
/// The user puts the outputs they care about in an order of preference.
/// With no order, nothing is ever switched and the system decides, as it
/// always has. With one:
///
/// - an output of the order that **connects** takes over, if it is
///   preferred to the one in use (an output outside the order counts as
///   least preferred);
/// - when the output in use **goes away**, the most preferred one that is
///   still connected is chosen;
/// - nothing else ever switches. In particular an output the user picked by
///   hand stays until one of those two things happens, and an output that
///   is not in the order is left to the system.
///
/// Decided 2026-12-16 as a first version, with the owner asleep; it is
/// theirs to change (`docs/design.md`, "Decisions left to the owner").
public enum DevicePriorityPolicy {
    /// The output to make the default now, or nil to leave things as they are.
    static func choice(
        priority: [DeviceUID], outputsBefore: Set<DeviceUID>, outputsNow: Set<DeviceUID>,
        defaultBefore: DeviceUID?, defaultNow: DeviceUID?
    ) -> DeviceUID? {
        let arrived = outputsNow.subtracting(outputsBefore)
        if let best = priority.firstIndex(where: arrived.contains) {
            let inUse = defaultNow.flatMap(priority.firstIndex(of:)) ?? Int.max
            return best < inUse ? priority[best] : nil
        }
        if let defaultBefore, !outputsNow.contains(defaultBefore) {
            let best = priority.first(where: outputsNow.contains)
            return best == defaultNow ? nil : best
        }
        return nil
    }
}
