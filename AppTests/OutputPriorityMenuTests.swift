import AudioEngine
@testable import MenuBarApp
import Testing

/// The "Preferred Outputs" menu.
@Suite struct OutputPriorityMenuTests {
    private func device(_ uid: String, out: Int = 2) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: uid.capitalized, transport: .usb, outputChannels: out, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
        )
    }

    private var devices: [DeviceInfo] { [device("speakers"), device("mic", out: 0), device("dell"), device("airpods")] }

    @Test func withNoOrderEveryOutputIsOfferedUnticked() {
        let menu = OutputPriorityMenu(priority: [], devices: devices)
        #expect(menu.items.map(\.uid) == ["speakers", "dell", "airpods"])
        #expect(menu.items.map(\.title) == ["Speakers", "Dell", "Airpods"])
        #expect(menu.items.allSatisfy { !$0.isOn })
    }

    @Test func preferredOutputsComeFirstInOrderAndNumbered() {
        let menu = OutputPriorityMenu(priority: ["airpods", "dell"], devices: devices)
        #expect(menu.items.map(\.title) == ["1. Airpods", "2. Dell", "Speakers"])
        #expect(menu.items.map(\.isOn) == [true, true, false])
    }

    @Test func anOutputThatIsAwayKeepsItsPlace() {
        let menu = OutputPriorityMenu(priority: ["headset", "dell"], devices: devices)
        #expect(menu.items.prefix(2).map(\.title) == ["1. Not Connected", "2. Dell"])
        #expect(menu.items.first?.uid == "headset")
    }

    @Test func tickingAddsAtTheEndAndUntickingRemoves() {
        let menu = OutputPriorityMenu(priority: ["airpods"], devices: devices)
        #expect(menu.toggling("dell") == ["airpods", "dell"])
        #expect(menu.toggling("airpods") == [])
    }
}
