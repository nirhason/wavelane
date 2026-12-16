@testable import AudioEngine
import Foundation
import Testing

/// The volume of an output that is not the one in use.
@Suite struct OtherOutputVolumeTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("other-output-tests-\(UUID().uuidString)", isDirectory: true)

    static let musicID = "com.apple.Music"

    private func makeEngine(defaultOutput: DeviceUID) async -> (Engine, FakeHAL) {
        let hal = FakeHAL(defaultOutput: defaultOutput)
        hal.simulateProcesses([audioProcess(10, Self.musicID, name: "Music", playing: true, devices: [defaultOutput])])
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        return (engine, hal)
    }

    private func volume(_ uid: DeviceUID, _ engine: Engine) async -> EndpointState? {
        await engine.currentSnapshot().outputVolumes.first { $0.deviceUID == uid }
    }

    @Test func everyOutputWithAVolumeIsListed() async {
        let (engine, _) = await makeEngine(defaultOutput: "builtin")
        let listed = await engine.currentSnapshot().outputVolumes
        #expect(listed.map(\.deviceUID) == ["builtin", "dell"])
        #expect(listed.map(\.control) == [.hardware, .software])
    }

    @Test func aHardwareOutputStepsWithoutTheOneInUseMoving() async {
        let (engine, hal) = await makeEngine(defaultOutput: "dell")
        let before = await engine.currentSnapshot().output
        await engine.apply(.stepVolume(of: "builtin", -1, fine: false))
        #expect(hal.levelCalls == [.init(level: 0.5 - Engine.step, uid: "builtin", scope: .output)])
        #expect(await volume("builtin", engine)?.level == 0.5 - Engine.step)
        #expect(await engine.currentSnapshot().output == before)
        #expect(hal.currentDefaultOutput == "dell")
    }

    /// Nothing tells us that it moved; the step still starts where it is.
    @Test func aStepStartsFromWhereTheOutputIsNow() async throws {
        let (engine, hal) = await makeEngine(defaultOutput: "dell")
        try hal.setHardwareLevel(0.25, deviceUID: "builtin", scope: .output)
        await engine.apply(.stepVolume(of: "builtin", 1, fine: true))
        #expect(hal.levelCalls.last?.level == 0.25 + Engine.fineStep)
    }

    @Test func aSoftwareOutputTurnsDownTheAppThatWasSentThere() async {
        let (engine, _) = await makeEngine(defaultOutput: "builtin")
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        await engine.apply(.stepVolume(of: "dell", -8, fine: false))
        #expect(await volume("dell", engine)?.level == 0.5)
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.spec.gain == VolumeTaper.gain(forSlider: 0.5))
        #expect(ConfigStore(directory: directory).load().softwareVolume["dell"]?.level == 0.5)
    }

    /// Its stored mute is not heard, so the level goes to nothing and back.
    @Test func mutingASoftwareOutputElsewhereSilencesItAndGivesItBack() async {
        let (engine, _) = await makeEngine(defaultOutput: "builtin")
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        await engine.apply(.stepVolume(of: "dell", -4, fine: false))
        await engine.apply(.toggleMute(of: "dell"))
        #expect(await volume("dell", engine) == EndpointState(deviceUID: "dell", level: 0, muted: true, control: .software))
        #expect(builder.sessions.first?.spec.gain == 0)
        await engine.apply(.toggleMute(of: "dell"))
        #expect(await volume("dell", engine) == EndpointState(deviceUID: "dell", level: 0.75, muted: false, control: .software))
    }

    @Test func aHardwareOutputIsMutedByItsOwnSwitch() async {
        let (engine, hal) = await makeEngine(defaultOutput: "dell")
        await engine.apply(.toggleMute(of: "builtin"))
        #expect(hal.muteCalls == [.init(muted: true, uid: "builtin", scope: .output)])
        #expect(await volume("builtin", engine)?.muted == true)
        await engine.apply(.stepVolume(of: "builtin", 1, fine: false))
        #expect(await volume("builtin", engine)?.muted == false)
    }

    /// The keys are ours on every output now, so the mute key has to work
    /// on one in use that has a volume and no mute switch, as it does in macOS.
    @Test func anOutputInUseWithNoMuteSwitchGoesToNothingAndBack() async {
        let (engine, hal) = await makeEngine(defaultOutput: "builtin")
        hal.simulateNoMute(["builtin"])
        await engine.apply(.toggleOutputMute)
        #expect(await engine.currentSnapshot().output == EndpointState(deviceUID: "builtin", level: 0, muted: true, control: .hardware))
        await engine.apply(.toggleOutputMute)
        #expect(await engine.currentSnapshot().output == EndpointState(deviceUID: "builtin", level: 0.5, muted: false, control: .hardware))
    }

    @Test func anUnknownOutputIsLeftAlone() async {
        let (engine, hal) = await makeEngine(defaultOutput: "builtin")
        await engine.apply(.stepVolume(of: "gone", 1, fine: false))
        await engine.apply(.toggleMute(of: "gone"))
        #expect(hal.levelCalls.isEmpty)
        #expect(hal.muteCalls.isEmpty)
    }
}
