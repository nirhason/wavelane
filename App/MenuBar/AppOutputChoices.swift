import AudioEngine

/// What an app's "Play On" menu offers: to follow the app, or one of the
/// outputs a strip can run on. A choice made for an output that is not
/// connected now stays visible, so that it can be seen and undone.
struct AppOutputChoices {
    struct Item: Equatable {
        /// nil: wherever the app itself plays.
        let uid: DeviceUID?
        let title: String
        let isChosen: Bool
        /// False for a chosen output that is not connected now.
        let isAvailable: Bool
    }

    let items: [Item]
    /// One line about where the app's sound goes, when the user chose that.
    let note: String?
    /// False when there is nothing to choose between.
    let isWorthShowing: Bool

    init(app: AppState, devices: [DeviceInfo]) {
        let chosen = app.outputDeviceUID
        let usable = devices.filter(\.supportsAppSessions)
        var items = [Item(uid: nil, title: "Same as the App", isChosen: chosen == nil, isAvailable: true)]
        items += usable.map { Item(uid: $0.uid, title: $0.name, isChosen: $0.uid == chosen, isAvailable: true) }
        let chosenDevice = usable.first { $0.uid == chosen }
        if let chosen, chosenDevice == nil {
            items.append(Item(uid: chosen, title: "Chosen Output (Not Connected)", isChosen: true, isAvailable: false))
        }
        self.items = items
        if let chosenDevice {
            note = "Plays on \(chosenDevice.name)"
        } else {
            note = chosen == nil ? nil : "Its chosen output is not connected"
        }
        isWorthShowing = usable.count > 1 || chosen != nil
    }
}
