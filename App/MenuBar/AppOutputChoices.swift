import AudioEngine

/// What the output button on an app's row offers: to leave it to the app, or
/// one of the outputs a strip can run on. An output that cannot have one yet
/// is listed too, greyed, so that nobody looks for it in vain. A choice made for an output that is not
/// connected now stays visible, so that it can be seen and undone.
struct AppOutputChoices {
    struct Item: Equatable {
        /// nil: wherever the app itself plays.
        let uid: DeviceUID?
        let title: String
        let isChosen: Bool
        /// False for a chosen output that is not connected now, and for one
        /// that per-app sound does not work on yet.
        let isAvailable: Bool
    }

    let items: [Item]
    /// Where the app's sound goes, in words.
    let help: String
    /// The chosen output, when it is connected.
    let chosenDevice: DeviceInfo?
    /// An output was chosen and is not there: the app plays by itself
    /// until it is.
    let isAway: Bool
    /// Where an app that nobody sent anywhere plays, when that is not the
    /// output in use: some apps have an output setting of their own.
    let elsewhere: DeviceInfo?
    /// What the row says under the app's name; nil while the app plays on
    /// the output in use, which the top of the panel names.
    var ownPlace: String? { chosenDevice?.name ?? (isAway ? "Not connected" : elsewhere?.name) }

    /// The same with the outputs it plays on besides: "Kitchen + 1".
    func place(and also: [DeviceInfo]) -> String? {
        guard let first = also.first else { return ownPlace }
        guard let ownPlace else { return also.count == 1 ? "+ \(first.name)" : "+ \(also.count) outputs" }
        return "\(ownPlace) + \(also.count)"
    }

    /// `all`: every device there is, also one the user keeps out of the
    /// menus: an app that plays there by itself still does.
    init(app: AppState, devices: [DeviceInfo], all: [DeviceInfo] = [], inUse: DeviceUID? = nil) {
        let chosen = app.outputDeviceUID
        let usable = devices.filter(\.supportsAppSessions)
        var items = [Item(uid: nil, title: "Automatic", isChosen: chosen == nil, isAvailable: true)]
        items += usable.map { Item(uid: $0.uid, title: $0.name, isChosen: $0.uid == chosen, isAvailable: true) }
        let chosenDevice = usable.first { $0.uid == chosen }
        if let chosen, chosenDevice == nil {
            items.append(Item(uid: chosen, title: "Chosen Output (Not Connected)", isChosen: true, isAvailable: false))
        }
        let unsupported = devices.filter { $0.isAlive && $0.outputChannels > 0 && !$0.supportsAppSessions && $0.uid != chosen }
        items += unsupported.map {
            Item(uid: $0.uid, title: "\($0.name) (Not Supported Yet)", isChosen: false, isAvailable: false)
        }
        self.items = items
        self.chosenDevice = chosenDevice
        isAway = chosen != nil && chosenDevice == nil
        let heardOn = app.isPresent && app.heardOn != inUse ? app.heardOn : nil
        elsewhere = chosen == nil ? all.first { $0.uid == heardOn } : nil
        if let chosenDevice {
            help = "Plays on \(chosenDevice.name)"
        } else if isAway {
            help = "Its chosen output is not connected. Until it is, the app plays where it would by itself."
        } else if let elsewhere {
            help = "Plays on \(elsewhere.name), as set in the app itself. Click to choose another output."
        } else {
            help = "Choose where this app plays"
        }
    }
}
