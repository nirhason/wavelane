@testable import AudioEngine
import Foundation
import Testing

/// Sending an app to another output, through the engine.
@Suite struct RedirectEngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("redirect-engine-tests-\(UUID().uuidString)", isDirectory: true)

    static let musicID = "com.apple.Music"
    static let music = audioProcess(10, musicID, name: "Music", playing: true, devices: ["builtin"])

    private func makeEngine(_ processes: [AudioProcess]) async -> (Engine, FakeHAL) {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateProcesses(processes)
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

    private var savedConfig: Config { ConfigStore(directory: directory).load() }

    @Test func sendingAnAppToAnotherOutputStartsItsStripThere() async throws {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        #expect(builder.sessions.map(\.spec.identity) == ["app:com.apple.Music@dell:48000"])
        #expect(builder.sessions.first?.spec.gain == 1)
        let row = try #require(await engine.currentSnapshot().apps.first)
        #expect(row.outputDeviceUID == "dell")
        #expect(row.status == .running)
        #expect(savedConfig.apps[Self.musicID]?.outputDeviceUID == "dell")
    }

    /// The panel shows where an app is heard, which is not always the
    /// output in use: an app may have picked an output by itself.
    @Test func aRowSaysWhereTheAppIsHeard() async throws {
        let onDell = audioProcess(10, Self.musicID, name: "Music", playing: true, devices: ["dell"])
        let (engine, _) = await makeEngine([onDell])
        // By its own choice, while the output in use is another one.
        #expect(await engine.currentSnapshot().output.deviceUID == "builtin")
        #expect(try #require(await engine.currentSnapshot().apps.first).heardOn == "dell")
        // Sent somewhere: there.
        await engine.apply(.setAppOutput(Self.musicID, "builtin"))
        #expect(try #require(await engine.currentSnapshot().apps.first).heardOn == "builtin")
        // Sent to an output that is not plugged in: still where it plays.
        await engine.apply(.setAppOutput(Self.musicID, "gone"))
        let row = try #require(await engine.currentSnapshot().apps.first)
        #expect(row.outputDeviceUID == "gone")
        #expect(row.heardOn == "dell")
    }

    @Test func sendingItBackStopsTheStripAndForgetsTheApp() async throws {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        await engine.apply(.setAppOutput(Self.musicID, nil))
        #expect(builder.sessions.first?.stopCount == 1)
        let row = try #require(await engine.currentSnapshot().apps.first)
        #expect(row.outputDeviceUID == nil)
        #expect(row.status == .inactive)
        #expect(savedConfig.apps[Self.musicID] == nil)
    }

    /// Moving between two outputs: the new strip runs before the old one
    /// stops, so the app is never heard where it plays by itself.
    @Test func movingBetweenOutputsReplacesTheStrip() async {
        let (engine, hal) = await makeEngine([Self.music])
        let second = DeviceInfo(
            uid: "second", name: "Second", transport: .displayPort, outputChannels: 2, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
        )
        let before = hal.snapshotCount
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell, second])
        hal.send(.topologyChanged)
        #expect(await eventually { hal.snapshotCount > before })
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        await engine.apply(.setAppOutput(Self.musicID, "second"))
        #expect(builder.sessions.map(\.spec.deviceUID) == ["dell", "second"])
        #expect(builder.sessions.map(\.stopCount) == [1, 0])
    }

    @Test func anOutputThatIsUnpluggedGivesTheAppBackAndIsRemembered() async throws {
        let (engine, hal) = await makeEngine([Self.music])
        await engine.apply(.setAppOutput(Self.musicID, "dell"))
        hal.simulateDevices([FakeHAL.builtIn])
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })
        let row = try #require(await engine.currentSnapshot().apps.first)
        #expect(row.outputDeviceUID == "dell")
        #expect(row.status == .inactive)
        // It comes back: so does the strip.
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell])
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.count == 2 })
        #expect(builder.sessions.last?.spec.deviceUID == "dell")
    }
}
