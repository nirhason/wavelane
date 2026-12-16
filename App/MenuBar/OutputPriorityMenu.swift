import AudioEngine

/// What the "Preferred Outputs" menu shows: the outputs the user ticked,
/// numbered in the order they were ticked, then the other outputs that are
/// connected. Ticking adds an output at the end of the order; unticking
/// takes it out. An output that is away keeps its place and can be unticked.
struct OutputPriorityMenu {
    struct Item: Equatable {
        let uid: DeviceUID
        let title: String
        let isOn: Bool
    }

    let items: [Item]
    private let priority: [DeviceUID]

    init(priority: [DeviceUID], devices: [DeviceInfo]) {
        self.priority = priority
        let outputs = devices.filter { $0.isAlive && $0.outputChannels > 0 }
        let preferred = priority.enumerated().map { index, uid in
            let name = outputs.first { $0.uid == uid }?.name ?? "Not Connected"
            return Item(uid: uid, title: "\(index + 1). \(name)", isOn: true)
        }
        let others = outputs.filter { !priority.contains($0.uid) }
            .map { Item(uid: $0.uid, title: $0.name, isOn: false) }
        items = preferred + others
    }

    /// The order after the user clicks an output in the menu.
    func toggling(_ uid: DeviceUID) -> [DeviceUID] {
        priority.contains(uid) ? priority.filter { $0 != uid } : priority + [uid]
    }
}
