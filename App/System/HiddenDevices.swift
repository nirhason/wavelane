import AudioEngine
import Foundation
import Observation

/// Devices that the user does not want in the lists: the display's speakers
/// nobody uses, a virtual device another app left behind. It is only about
/// what is offered; nothing about the device or its sound changes.
@MainActor @Observable
final class HiddenDevices {
    private(set) var uids: Set<DeviceUID>

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults?
    private static let key = "hiddenDevices"

    /// Without preferences they last as long as this object.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        uids = Set(defaults?.stringArray(forKey: Self.key) ?? [])
    }

    func contains(_ uid: DeviceUID) -> Bool { uids.contains(uid) }

    func set(_ uid: DeviceUID, hidden: Bool) {
        guard hidden != uids.contains(uid) else { return }
        if hidden { uids.insert(uid) } else { uids.remove(uid) }
        defaults?.set(uids.sorted(), forKey: Self.key)
        onChange?()
    }

    /// The devices to offer. One in use is always there, or the list would
    /// say that nothing is.
    func offered(_ devices: [DeviceInfo], keeping used: DeviceUID?) -> [DeviceInfo] {
        devices.filter { $0.uid == used || !uids.contains($0.uid) }
    }
}
