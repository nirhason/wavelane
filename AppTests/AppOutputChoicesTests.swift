import AudioEngine
@testable import MenuBarApp
import Testing

/// The "Play On" menu of an app's row.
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
        #expect(choices.items.first == .init(uid: nil, title: "Same as the App", isChosen: true, isAvailable: true))
    }

    @Test func onlyOutputsThatCanCarryAStripAreOffered() {
        let choices = AppOutputChoices(app: app(), devices: devices)
        #expect(choices.items.dropFirst().map(\.uid) == ["speakers", "display"])
        #expect(choices.items.dropFirst().map(\.title) == ["Speakers", "Display"])
        #expect(choices.items.dropFirst().allSatisfy { !$0.isChosen && $0.isAvailable })
    }

    @Test func theChosenOutputIsMarked() {
        let choices = AppOutputChoices(app: app(output: "display"), devices: devices)
        #expect(choices.items.filter(\.isChosen).map(\.uid) == ["display"])
        #expect(choices.note == "Plays on Display")
    }

    /// The choice is kept while the output is away, and the menu says so
    /// instead of showing nothing as chosen.
    @Test func anOutputThatIsAwayIsStillShownAsChosen() {
        let choices = AppOutputChoices(app: app(output: "airpods"), devices: devices)
        #expect(choices.items.last == .init(
            uid: "airpods", title: "Chosen Output (Not Connected)", isChosen: true, isAvailable: false
        ))
        #expect(choices.items.filter(\.isChosen).count == 1)
        #expect(choices.note == "Its chosen output is not connected")
    }

    @Test func anAppThatFollowsItselfHasNoNote() {
        #expect(AppOutputChoices(app: app(), devices: devices).note == nil)
    }

    /// With one usable output there is nowhere to send an app.
    @Test func oneOutputIsNoChoice() {
        #expect(!AppOutputChoices(app: app(), devices: [device("speakers"), device("headset", in: 1)]).isWorthShowing)
        #expect(AppOutputChoices(app: app(), devices: devices).isWorthShowing)
        // A choice made earlier can always be undone.
        #expect(AppOutputChoices(app: app(output: "gone"), devices: [device("speakers")]).isWorthShowing)
    }
}
