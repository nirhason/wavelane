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
/// - if the system moves, on such a connection, to an output ranked below
///   the one that was in use, the one that was in use is put back;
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
        func rank(_ uid: DeviceUID?) -> Int { uid.flatMap(priority.firstIndex(of:)) ?? Int.max }
        let arrived = outputsNow.subtracting(outputsBefore)
        if let best = priority.firstIndex(where: arrived.contains) {
            // What the newcomer has to beat is the output that was in use
            // when it arrived, wherever the system has moved since.
            let stillThere = defaultBefore.map(outputsNow.contains) ?? false
            let inUse = stillThere ? rank(defaultBefore) : rank(defaultNow)
            if best < inUse { return priority[best] == defaultNow ? nil : priority[best] }
            // It does not beat it. If the system moved to something the user
            // ranked lower all the same, go back.
            if stillThere, defaultNow != defaultBefore, rank(defaultNow) > inUse { return defaultBefore }
            return nil
        }
        if let defaultBefore, !outputsNow.contains(defaultBefore) {
            let best = priority.first(where: outputsNow.contains)
            return best == defaultNow ? nil : best
        }
        return nil
    }
}
