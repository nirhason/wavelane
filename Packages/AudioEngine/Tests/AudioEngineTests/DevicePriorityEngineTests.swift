@testable import AudioEngine
import Foundation
import Testing

/// The order of preferred outputs, through the engine.
@Suite struct DevicePriorityEngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("priority-tests-\(UUID().uuidString)", isDirectory: true)

    private func makeEngine(_ hal: FakeHAL) async -> Engine {
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20), watchdogInterval: nil, ownPID: 1
        )
        await engine.start()
        return engine
    }

    private func devicesChange(_ hal: FakeHAL, to devices: [DeviceInfo]) async {
        let before = hal.snapshotCount
        hal.simulateDevices(devices)
        hal.send(.topologyChanged)
        #expect(await eventually { hal.snapshotCount > before })
        // And the look that follows when things have settled.
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// An output that is back before things have settled was never gone.
    @Test func anOutputThatFlickersSwitchesNothing() async throws {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(150), watchdogInterval: nil, ownPID: 1
        )
        await engine.start()
        await engine.apply(.selectDevice("builtin", role: .output))
        await engine.apply(.setOutputPriority(["dell", "builtin"]))
        let calls = hal.defaultDeviceCalls.count
        // Once as the first thing that happens, once in the middle of others.
        for leading in [[], [HALEvent.processesChanged]] {
            for event in leading {
                let before = hal.snapshotCount
                hal.send(event)
                #expect(await eventually { hal.snapshotCount > before })
            }
            let before = hal.snapshotCount
            hal.simulateDevices([FakeHAL.builtIn])
            hal.send(.topologyChanged)
            #expect(await eventually { hal.snapshotCount > before })
            hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell])
            hal.send(.topologyChanged)
            try await Task.sleep(for: .milliseconds(600))
            #expect(hal.defaultDeviceCalls.count == calls)
        }
    }

    @Test func theOrderIsKeptAndShown() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "builtin"))
        await engine.apply(.setOutputPriority(["dell", "builtin", "dell", ""]))
        #expect(await engine.currentSnapshot().outputPriority == ["dell", "builtin"])
        #expect(ConfigStore(directory: directory).load().outputPriority == ["dell", "builtin"])
    }

    @Test func aPreferredOutputThatConnectsBecomesTheOutput() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateDevices([FakeHAL.builtIn])
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputPriority(["dell", "builtin"]))
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(await eventually { hal.defaultDeviceCalls.last?.uid == "dell" })
        #expect(await eventually { await engine.currentSnapshot().output.deviceUID == "dell" })
    }

    @Test func withNoOrderConnectingSwitchesNothing() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateDevices([FakeHAL.builtIn])
        let engine = await makeEngine(hal)
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(hal.defaultDeviceCalls.isEmpty)
        #expect(await engine.currentSnapshot().output.deviceUID == "builtin")
    }

    /// Putting an order in place is not itself a reason to switch.
    @Test func settingTheOrderSwitchesNothingByItself() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputPriority(["dell", "builtin"]))
        #expect(hal.defaultDeviceCalls.isEmpty)
    }

    @Test func whenTheOutputInUseGoesAwayTheNextPreferredOneIsChosen() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let third = DeviceInfo(
            uid: "third", name: "Third", transport: .usb, outputChannels: 2, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
        )
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell, third])
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputPriority(["dell", "third", "builtin"]))
        // The system falls back to the built-in output on its own.
        hal.simulateDefaultOutput("builtin")
        await devicesChange(hal, to: [FakeHAL.builtIn, third])
        #expect(await eventually { hal.defaultDeviceCalls.last?.uid == "third" })
    }

    /// Going to sleep and waking up makes outputs vanish and come back.
    /// None of that is the user plugging something in.
    @Test func sleepingAndWakingSwitchesNothing() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell])
        let engine = await makeEngine(hal)
        // The user ranks the monitor first, and is on the speakers by choice.
        await engine.apply(.setOutputPriority(["dell", "builtin"]))
        await engine.apply(.systemWillSleep)
        await devicesChange(hal, to: [FakeHAL.builtIn])
        await engine.apply(.systemDidWake)
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(hal.defaultDeviceCalls.isEmpty)

        // Later, a real unplugging and plugging in still counts.
        clock.advance(by: .seconds(60))
        await devicesChange(hal, to: [FakeHAL.builtIn])
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(await eventually { hal.defaultDeviceCalls.last?.uid == "dell" })
    }

    @Test func theAudioServiceRestartingSwitchesNothing() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell])
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputPriority(["dell", "builtin"]))
        let before = hal.snapshotCount
        hal.simulateDevices([FakeHAL.builtIn])
        hal.send(.serviceRestarted)
        #expect(await eventually { hal.snapshotCount > before })
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(hal.defaultDeviceCalls.isEmpty)
        _ = engine
    }

    @Test func inSafeModeNothingIsSwitched() async {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateDevices([FakeHAL.builtIn])
        try? ConfigStore(directory: directory).save({
            var config = Config()
            config.outputPriority = ["dell", "builtin"]
            return config
        }())
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20), watchdogInterval: nil, ownPID: 1,
            safeMode: true
        )
        await engine.start()
        await devicesChange(hal, to: [FakeHAL.builtIn, FakeHAL.dell])
        #expect(hal.defaultDeviceCalls.isEmpty)
    }
}
