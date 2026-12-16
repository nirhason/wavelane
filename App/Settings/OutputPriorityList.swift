import AudioEngine

/// The outputs the user prefers, in their order, and the others that are
/// connected and could be added. One that is away keeps its place.
struct OutputPriorityList: Equatable {
    struct Item: Equatable, Identifiable {
        let uid: DeviceUID
        /// Nil while it is not connected: only the system knows its name.
        let device: DeviceInfo?
        var id: DeviceUID { uid }
        var name: String { device?.name ?? "Not Connected" }
    }

    let preferred: [Item]
    let others: [Item]
    private let priority: [DeviceUID]

    init(priority: [DeviceUID], devices: [DeviceInfo]) {
        self.priority = priority
        let outputs = devices.filter { $0.isAlive && $0.outputChannels > 0 }
        preferred = priority.map { uid in Item(uid: uid, device: outputs.first { $0.uid == uid }) }
        others = outputs.filter { !priority.contains($0.uid) }.map { Item(uid: $0.uid, device: $0) }
    }

    func adding(_ uid: DeviceUID) -> [DeviceUID] { priority.contains(uid) ? priority : priority + [uid] }
    func removing(_ uid: DeviceUID) -> [DeviceUID] { priority.filter { $0 != uid } }

    /// Dropped on another one: takes its place, and that one moves over.
    func moving(_ uid: DeviceUID, to other: DeviceUID) -> [DeviceUID] {
        guard let from = priority.firstIndex(of: uid), let to = priority.firstIndex(of: other) else { return priority }
        return moving(uid, by: to - from)
    }

    /// Swaps an output with its neighbour above (-1) or below (+1).
    func moving(_ uid: DeviceUID, by places: Int) -> [DeviceUID] {
        guard let index = priority.firstIndex(of: uid), priority.indices.contains(index + places) else { return priority }
        var order = priority
        order.remove(at: index)
        order.insert(uid, at: index + places)
        return order
    }
}
