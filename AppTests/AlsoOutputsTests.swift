import AudioEngine
import Testing
@testable import MenuBarApp

@Suite struct AlsoOutputChoicesTests {
    private func device(_ uid: String, out: Int = 2, in input: Int = 0) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: uid.capitalized, transport: .usb, outputChannels: out, inputChannels: input,
            sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
        )
    }

    private var devices: [DeviceInfo] { [device("a"), device("b"), device("c"), device("mic", out: 0, in: 1), device("headset", in: 1)] }

    @Test func everyOutputButTheFirstIsOffered() {
        let choices = AlsoOutputChoices(chosen: ["b"], devices: devices, first: "a")
        #expect(choices.items.map(\.id) == ["b", "c"])
        #expect(choices.playing.map(\.uid) == ["b"])
    }

    /// Chosen, and then made the output itself: it does not play twice, and
    /// plays along again once another is the output.
    @Test func theOutputInUseDoesNotPlayAlongWithItself() {
        #expect(AlsoOutputChoices(chosen: ["a"], devices: devices, first: "a").playing.isEmpty)
        #expect(AlsoOutputChoices(chosen: ["a"], devices: devices, first: "b").playing.map(\.uid) == ["a"])
    }

    @Test func anOutputThatIsAwayStaysChosen() {
        let choices = AlsoOutputChoices(chosen: ["away", "b"], devices: devices, first: "a")
        #expect(choices.toggling("c") == ["away", "b", "c"])
        #expect(choices.toggling("b") == ["away"])
    }

    @Test func theRowSaysWhereElseAnAppPlays() {
        func place(_ output: DeviceUID?, _ also: [String]) -> String? {
            let app = AppState(
                id: "m", name: "M", mainPID: 1, volume: 1, muted: false, pinned: false, hidden: false, exclusion: nil,
                isPlaying: true, isPresent: true, status: .inactive, isControllable: true, outputDeviceUID: output
            )
            return AppOutputChoices(app: app, devices: devices).place(and: also.map { device($0) })
        }
        #expect(place(nil, []) == nil)
        #expect(place(nil, ["b"]) == "+ B")
        #expect(place(nil, ["b", "c"]) == "+ 2 outputs")
        #expect(place("a", ["b"]) == "A + 1")
    }
}
