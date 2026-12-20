import AudioEngine
@testable import MenuBarApp
import Testing

/// The output button of an app's row.
@Suite struct AppOutputChoicesTests {
    private func device(_ uid: String, out: Int = 2, in input: Int = 0, alive: Bool = true) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: uid.capitalized, transport: .usb, outputChannels: out, inputChannels: input,
            sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: alive
        )
    }

    private func app(output: String? = nil) -> AppState {
        AppState(
            id: "music", name: "Music", mainPID: 1, volume: 1, muted: false, pinned: false, hidden: false,
            exclusion: nil, isPlaying: true, isPresent: true, status: .inactive, isControllable: true,
            outputDeviceUID: output
        )
    }

    private var devices: [DeviceInfo] {
        [device("speakers"), device("mic", out: 0, in: 1), device("headset", in: 1), device("display")]
    }

    @Test func theFirstChoiceIsToFollowTheApp() {
        let choices = AppOutputChoices(app: app(), devices: devices)
        #expect(choices.items.first == .init(uid: nil, title: "Automatic", isChosen: true, isAvailable: true))
    }

    @Test func onlyOutputsThatCanCarryAStripAreOffered() {
        let offered = AppOutputChoices(app: app(), devices: devices).items.dropFirst().filter(\.isAvailable)
        #expect(offered.map(\.uid) == ["speakers", "display"])
        #expect(offered.map(\.title) == ["Speakers", "Display"])
        #expect(offered.allSatisfy { !$0.isChosen })
    }

    /// Left out without a word, a headset would look like a fault.
    @Test func anOutputThatCannotCarryAStripIsListedAndSaysSo() {
        let choices = AppOutputChoices(app: app(), devices: devices)
        #expect(choices.items.last == .init(
            uid: "headset", title: "Headset (Not Supported Yet)", isChosen: false, isAvailable: false
        ))
        #expect(!choices.items.contains { $0.uid == "mic" })
    }

    @Test func theChosenOutputIsMarked() {
        let choices = AppOutputChoices(app: app(output: "display"), devices: devices)
        #expect(choices.items.filter(\.isChosen).map(\.uid) == ["display"])
        #expect(choices.help == "Plays on Display")
        #expect(choices.chosenDevice?.uid == "display")
        #expect(choices.ownPlace == "Display")
        #expect(!choices.isAway)
    }

    /// The choice is kept while the output is away, and the menu says so
    /// instead of showing nothing as chosen.
    @Test func anOutputThatIsAwayIsStillShownAsChosen() {
        let choices = AppOutputChoices(app: app(output: "airpods"), devices: devices)
        #expect(choices.items.contains(.init(
            uid: "airpods", title: "Chosen Output (Not Connected)", isChosen: true, isAvailable: false
        )))
        #expect(choices.items.filter(\.isChosen).count == 1)
        #expect(choices.isAway)
        #expect(choices.ownPlace == "Not connected")
        #expect(choices.chosenDevice == nil)
    }

    /// VLC, say, can be set to an output in its own settings.
    @Test func anAppThatPlaysElsewhereByItselfSaysWhere() {
        var vlc = app()
        vlc.heardOn = "display"
        let choices = AppOutputChoices(app: vlc, devices: devices, all: devices, inUse: "speakers")
        #expect(choices.elsewhere?.uid == "display")
        #expect(choices.ownPlace == "Display")
        #expect(choices.chosenDevice == nil)
        #expect(choices.items.first?.isChosen == true)
        // Also when the user keeps that output out of the menus.
        #expect(AppOutputChoices(app: vlc, devices: [], all: devices, inUse: "speakers").ownPlace == "Display")
    }

    @Test func anAppOnTheOutputInUseSaysNothing() {
        var music = app()
        music.heardOn = "speakers"
        #expect(AppOutputChoices(app: music, devices: devices, all: devices, inUse: "speakers").ownPlace == nil)
    }

    /// The choice is what the row speaks of, also while it is away.
    @Test func aChosenOutputComesBeforeWhereTheAppPlaysByItself() {
        var away = app(output: "airpods")
        away.heardOn = "display"
        let choices = AppOutputChoices(app: away, devices: devices, all: devices, inUse: "speakers")
        #expect(choices.ownPlace == "Not connected")
        #expect(choices.elsewhere == nil)
    }

    @Test func anAppThatFollowsItselfHasNoChosenOutput() {
        let choices = AppOutputChoices(app: app(), devices: devices)
        #expect(choices.ownPlace == nil)
        #expect(choices.chosenDevice == nil)
        #expect(!choices.isAway)
    }
}
