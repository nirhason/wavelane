@testable import AudioEngine
import Testing

/// Which output to switch to when outputs come and go.
@Suite struct DevicePriorityPolicyTests {
    private func choice(
        _ priority: [DeviceUID], before: Set<DeviceUID>, after: Set<DeviceUID>,
        defaultBefore: DeviceUID?, defaultNow: DeviceUID?
    ) -> DeviceUID? {
        DevicePriorityPolicy.choice(
            priority: priority, outputsBefore: before, outputsNow: after,
            defaultBefore: defaultBefore, defaultNow: defaultNow
        )
    }

    @Test func withNoOrderNothingIsEverSwitched() {
        #expect(choice([], before: ["speakers"], after: ["speakers", "airpods"], defaultBefore: "speakers", defaultNow: "speakers") == nil)
        #expect(choice([], before: ["speakers", "dell"], after: ["speakers"], defaultBefore: "dell", defaultNow: "speakers") == nil)
    }

    @Test func aPreferredOutputThatConnectsTakesOver() {
        #expect(choice(["airpods", "dell"], before: ["dell"], after: ["dell", "airpods"], defaultBefore: "dell", defaultNow: "dell") == "airpods")
    }

    @Test func aLessPreferredOutputThatConnectsDoesNot() {
        #expect(choice(["airpods", "dell"], before: ["airpods"], after: ["dell", "airpods"], defaultBefore: "airpods", defaultNow: "airpods") == nil)
    }

    /// Whatever the system did on its own when the output arrived.
    @Test func itTakesOverEvenIfTheSystemAlreadySwitchedSomewhereElse() {
        #expect(choice(["airpods", "dell"], before: ["dell"], after: ["dell", "airpods", "hdmi"], defaultBefore: "dell", defaultNow: "hdmi") == "airpods")
    }

    /// The system likes to move to whatever was plugged in last. If that is
    /// an output the user ranked below the one they were using, go back.
    @Test func aLessPreferredNewcomerTheSystemMovedToGivesWayToTheOneInUse() {
        #expect(choice(["airpods", "dell"], before: ["airpods"], after: ["dell", "airpods"], defaultBefore: "airpods", defaultNow: "dell") == "airpods")
        // But not to an output the user never ranked: that is the system's business.
        #expect(choice(["dell"], before: ["speakers"], after: ["speakers", "hdmi", "dell"], defaultBefore: "speakers", defaultNow: "dell") == nil)
    }

    @Test func nothingIsDoneWhenTheSystemAlreadyChoseIt() {
        #expect(choice(["airpods", "dell"], before: ["dell"], after: ["dell", "airpods"], defaultBefore: "dell", defaultNow: "airpods") == nil)
    }

    /// An output in the order beats one the user never put in it.
    @Test func anOutputInTheOrderBeatsOneThatIsNot() {
        #expect(choice(["dell"], before: ["speakers"], after: ["speakers", "dell"], defaultBefore: "speakers", defaultNow: "speakers") == "dell")
    }

    @Test func anOutputThatIsNotInTheOrderIsLeftToTheSystem() {
        #expect(choice(["dell"], before: ["dell"], after: ["dell", "headset"], defaultBefore: "dell", defaultNow: "headset") == nil)
    }

    @Test func whenTheOutputInUseGoesAwayTheBestOneLeftIsChosen() {
        #expect(choice(["airpods", "dell", "speakers"], before: ["airpods", "dell", "speakers"], after: ["dell", "speakers"], defaultBefore: "airpods", defaultNow: "speakers") == "dell")
        // Already there: nothing to do.
        #expect(choice(["airpods", "dell"], before: ["airpods", "dell"], after: ["dell"], defaultBefore: "airpods", defaultNow: "dell") == nil)
        // Nothing of the order is left: the system's choice stands.
        #expect(choice(["airpods"], before: ["airpods", "speakers"], after: ["speakers"], defaultBefore: "airpods", defaultNow: "speakers") == nil)
    }

    /// The user picked another output by hand; an unrelated output going
    /// away is no reason to undo that.
    @Test func aChoiceMadeByHandIsKeptWhileNothingRelevantChanges() {
        #expect(choice(["airpods", "dell"], before: ["airpods", "dell", "hdmi"], after: ["airpods", "dell"], defaultBefore: "dell", defaultNow: "dell") == nil)
        #expect(choice(["airpods", "dell"], before: ["airpods", "dell"], after: ["airpods", "dell"], defaultBefore: "dell", defaultNow: "dell") == nil)
    }
}
