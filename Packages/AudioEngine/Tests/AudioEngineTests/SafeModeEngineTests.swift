@testable import AudioEngine
import Foundation
import Testing

/// The engine in Safe Mode: it shows everything and touches no sound.
@Suite struct SafeModeEngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("safe-mode-tests-\(UUID().uuidString)", isDirectory: true)

    static let music = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])

    private func makeEngine(safeMode: Bool) async -> Engine {
        var config = Config()
        config.softwareVolume["dell"] = .init(level: 0.5, muted: false)
        config.apps["com.apple.Music"] = AppSettings(volume: 0.5)
        try? ConfigStore(directory: directory).save(config)
        let hal = FakeHAL(defaultOutput: "dell")
        hal.simulateProcesses([Self.music])
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1,
            safeMode: safeMode
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        return engine
    }

    @Test func aNormalStartBuildsWhatTheSettingsCallFor() async {
        let engine = await makeEngine(safeMode: false)
        #expect(builder.sessions.count == 2)
        #expect(await !engine.currentSnapshot().safeMode)
    }

    @Test func inSafeModeNothingIsBuiltAndTheSnapshotSaysSo() async {
        let engine = await makeEngine(safeMode: true)
        #expect(builder.sessions.isEmpty)
        let snapshot = await engine.currentSnapshot()
        #expect(snapshot.safeMode)
        // What the user chose is still shown, and still theirs.
        #expect(snapshot.apps.first?.volume == 0.5)
        #expect(snapshot.softwareVolumeStatus == .inactive)
    }

    @Test func changesMadeInSafeModeAreKeptButBuildNothing() async {
        let engine = await makeEngine(safeMode: true)
        await engine.apply(.setAppVolume("com.apple.Music", 0.25))
        await engine.apply(.setPanelOpen(true))
        await engine.tick()
        #expect(builder.sessions.isEmpty)
        #expect(ConfigStore(directory: directory).load().apps["com.apple.Music"]?.volume == 0.25)
    }

    @Test func leavingSafeModeBuildsEverything() async {
        let engine = await makeEngine(safeMode: true)
        await engine.apply(.leaveSafeMode)
        await engine.waitForProbe()
        #expect(builder.sessions.count == 2)
        #expect(await !engine.currentSnapshot().safeMode)
    }

    /// Safe Mode is for this launch. Sleeping and waking must not end it.
    @Test func wakingUpDoesNotLeaveSafeMode() async {
        let engine = await makeEngine(safeMode: true)
        await engine.apply(.systemWillSleep)
        await engine.apply(.systemDidWake)
        #expect(builder.sessions.isEmpty)
        #expect(await engine.currentSnapshot().safeMode)
    }

    /// Asking for the permission plays and listens to a test sound. Not in
    /// Safe Mode: it waits until the user turns things back on.
    @Test func thePermissionIsNotTriedInSafeMode() async {
        let engine = await makeEngine(safeMode: true)
        #expect(probe.count == 0)
        await engine.apply(.leaveSafeMode)
        await engine.waitForProbe()
        #expect(probe.count == 1)
    }

    /// With nothing running, this app has no say over the output's volume,
    /// and must not say it has: the volume keys would be taken and do nothing.
    @Test func inSafeModeTheOutputIsNotOursToControl() async {
        let engine = await makeEngine(safeMode: true)
        #expect(await engine.currentSnapshot().output.control == .unavailable)
        await engine.apply(.leaveSafeMode)
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().output.control == .software)
    }
}
