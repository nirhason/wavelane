@testable import AudioEngine
import Foundation
import Testing

/// The engine's per-app side: rows, commands, strips and meters.
@Suite struct AppEngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("app-engine-tests-\(UUID().uuidString)", isDirectory: true)

    static let musicID = "com.apple.Music"
    static let music = audioProcess(10, musicID, name: "Music", playing: true, devices: ["builtin"])
    static let safari = ProcessOwner(pid: 100, bundleID: "com.apple.Safari", name: "Safari")
    static let safariHelper = audioProcess(
        205, "com.apple.WebKit.GPU", isApp: false, playing: true, devices: ["builtin"], owner: safari
    )
    static let zoom = audioProcess(30, "us.zoom.xos", name: "zoom.us", playing: true, devices: ["builtin"])

    private func makeEngine(
        _ processes: [AudioProcess], defaultOutput: DeviceUID = "builtin", permissionSettled: Bool = true
    ) async -> (Engine, FakeHAL) {
        let hal = FakeHAL(defaultOutput: defaultOutput)
        hal.simulateProcesses(processes)
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1
        )
        await engine.start()
        if permissionSettled {
            await engine.apply(.requestCapturePermission)
            await engine.waitForProbe()
        }
        return (engine, hal)
    }

    private var savedConfig: Config { ConfigStore(directory: directory).load() }

    /// Long enough for a strip that is no longer called for to be let go.
    private func lingerPasses(_ engine: Engine) async {
        clock.advance(by: Engine.lingerPeriod + .seconds(1))
        await engine.tick()
    }

    private func apps(_ engine: Engine) async -> [AppState] { await engine.currentSnapshot().apps }

    // MARK: Rows

    @Test func aPlayingAppGetsARow() async throws {
        let (engine, _) = await makeEngine([Self.music, Self.safariHelper])
        let rows = await apps(engine)
        #expect(rows.map(\.id) == [Self.musicID, "com.apple.Safari"])
        let row = try #require(rows.first)
        #expect(row.name == "Music")
        #expect(row.mainPID == 10)
        #expect(row.volume == 1)
        #expect(!row.muted && !row.pinned && !row.hidden)
        #expect(row.exclusion == nil)
        #expect(row.isPlaying && row.isPresent && row.isControllable)
        #expect(row.status == .inactive)
        #expect(rows.last?.mainPID == 100)
    }

    @Test func anAppThatWentQuietKeepsItsRowWhileItHasAudioOpen() async {
        let (engine, hal) = await makeEngine([Self.music])
        hal.simulateProcesses([audioProcess(10, Self.musicID, name: "Music", devices: ["builtin"])])
        hal.send(.processesChanged)
        #expect(await eventually { await self.apps(engine).first?.isPlaying == false })
        #expect(await apps(engine).map(\.id) == [Self.musicID])

        // Once it lets go of audio altogether it is gone, and starts afresh.
        hal.simulateProcesses([])
        hal.send(.processesChanged)
        #expect(await eventually { await self.apps(engine).isEmpty })
        hal.simulateProcesses([audioProcess(10, Self.musicID, name: "Music", devices: ["builtin"])])
        hal.send(.processesChanged)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await apps(engine).isEmpty)
    }

    @Test func anAppThatNeverPlayedAndABackgroundServiceHaveNoRow() async {
        let (engine, _) = await makeEngine([
            audioProcess(10, Self.musicID, name: "Music"),
            audioProcess(7, "com.apple.audio.daemon", isApp: false, playing: true, devices: ["builtin"]),
        ])
        #expect(await apps(engine).isEmpty)
    }

    @Test func aPinnedAppKeepsItsRowWhenItIsNotRunning() async throws {
        let (engine, hal) = await makeEngine([Self.music])
        await engine.apply(.setAppPinned(Self.musicID, true))
        hal.simulateProcesses([])
        hal.send(.processesChanged)
        #expect(await eventually { await self.apps(engine).first?.isPresent == false })
        let row = try #require(await apps(engine).first)
        #expect(row.id == Self.musicID)
        #expect(row.name == "Music")
        #expect(row.pinned)
        #expect(!row.isPlaying)
        #expect(savedConfig.apps[Self.musicID]?.name == "Music")
    }

    @Test func aCallAppIsShownAsLeftAlone() async {
        let (engine, _) = await makeEngine([Self.zoom])
        #expect(await apps(engine).first?.exclusion == .conferencing)
        await engine.apply(.setAppVolume("us.zoom.xos", 0.5))
        #expect(builder.makeCount == 0)
    }

    @Test func anAppOnAnOutputWithInputsCannotBeControlledYet() async {
        let hal = FakeHAL(defaultOutput: "headset")
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.headset, FakeHAL.mic])
        hal.simulateProcesses([audioProcess(10, Self.musicID, name: "Music", playing: true, devices: ["headset"])])
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1
        )
        await engine.start()
        #expect(await apps(engine).first?.isControllable == false)
    }

    // MARK: Volume and mute

    @Test func settingAnAppVolumeBuildsAStripAndSavesIt() async {
        let (engine, _) = await makeEngine([Self.music, Self.safariHelper])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        #expect(builder.sessions.map(\.spec.identity) == ["app:com.apple.Music@builtin:48000"])
        #expect(builder.sessions.first?.spec.gain == BoostMapping.gain(forVolume: 0.5))
        #expect(builder.sessions.first?.spec.processes == [10])
        #expect(savedConfig.apps[Self.musicID]?.volume == 0.5)
        let row = await apps(engine).first
        #expect(row?.volume == 0.5)
        #expect(row?.status == .running)
    }

    @Test func draggingAnAppSliderChangesTheGainOfTheRunningStrip() async {
        let (engine, _) = await makeEngine([Self.music])
        for step in 1...10 { await engine.apply(.setAppVolume(Self.musicID, Float(step) / 20)) }
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].setGainCalls.count == 9)
    }

    @Test func backToFullVolumeStopsTheStripAndForgetsTheSetting() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        #expect(savedConfig.apps.isEmpty)
        // The strip goes a moment later, not on the spot.
        await lingerPasses(engine)
        #expect(builder.sessions.first?.stopCount == 1)
        #expect(await apps(engine).first?.status == .inactive)
    }

    @Test func appVolumeGoesUpToFourTimesAndNoFurther() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 9))
        #expect(await apps(engine).first?.volume == 4)
        #expect(builder.sessions.first?.spec.gain == BoostMapping.gain(forVolume: 4))
        await engine.apply(.setAppVolume(Self.musicID, -3))
        #expect(await apps(engine).first?.volume == 0)
        await engine.apply(.setAppVolume(Self.musicID, .nan))
        #expect(await apps(engine).first?.volume == 0)
    }

    @Test func mutingAnAppKeepsItsVolumeAndMovingTheSliderUnmutes() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppMuted(Self.musicID, true))
        #expect(await apps(engine).first?.muted == true)
        #expect(await apps(engine).first?.volume == 0.5)
        #expect(builder.sessions.first?.spec.gain == 0)
        await engine.apply(.setAppVolume(Self.musicID, 0.6))
        #expect(await apps(engine).first?.muted == false)
        #expect(builder.makeCount == 1)
    }

    @Test func mutingAnAppAtFullVolumeBuildsASilentStrip() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppMuted(Self.musicID, true))
        #expect(builder.sessions.map(\.spec.gain) == [0])
        await engine.apply(.setAppMuted(Self.musicID, false))
        #expect(builder.sessions.first?.spec.gain == 1)
        await lingerPasses(engine)
        #expect(builder.sessions.first?.stopCount == 1)
    }

    @Test func savedAppSettingsApplyWhenTheAppAppears() async throws {
        var config = Config()
        config.apps[Self.musicID] = AppSettings(volume: 0.25)
        try ConfigStore(directory: directory).save(config)
        let (engine, hal) = await makeEngine([])
        #expect(builder.makeCount == 0)
        // The strip is ready as soon as the app opens audio, before it plays.
        hal.simulateProcesses([audioProcess(10, Self.musicID, name: "Music")])
        hal.send(.processesChanged)
        #expect(await eventually { self.builder.makeCount == 1 })
        #expect(builder.sessions.first?.spec.gain == BoostMapping.gain(forVolume: 0.25))
        #expect(await apps(engine).first?.volume == 0.25)
    }

    @Test func aNewHelperReachesTheRunningStrip() async {
        let app = audioProcess(100, "com.apple.Safari", name: "Safari")
        let (engine, hal) = await makeEngine([app, Self.safariHelper])
        await engine.apply(.setAppVolume("com.apple.Safari", 0.5))
        #expect(builder.sessions.first?.spec.processes == [100, 205])
        let second = audioProcess(
            206, "com.apple.WebKit.GPU", isApp: false, playing: true, devices: ["builtin"], owner: Self.safari
        )
        hal.simulateProcesses([app, Self.safariHelper, second])
        hal.send(.processesChanged)
        #expect(await eventually { self.builder.sessions.first?.setProcessesCalls == [[100, 205, 206]] })
        #expect(builder.makeCount == 1)
    }

    @Test func anAppVolumeAsksForThePermissionBeforeAnythingIsTapped() async {
        let (engine, _) = await makeEngine([Self.music], permissionSettled: false)
        #expect(probe.count == 0)
        probe.neverAnswers = true
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        // The question is out and unanswered: nothing may be tapped yet.
        #expect(await eventually { self.probe.count == 1 })
        #expect(builder.makeCount == 0)
        #expect(await engine.currentSnapshot().capturePermission == .requesting)
    }

    @Test func aGrantedPermissionStartsTheWaitingStrip() async {
        let (engine, _) = await makeEngine([Self.music], permissionSettled: false)
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.waitForProbe()
        #expect(probe.count == 1)
        #expect(builder.makeCount == 1)
    }

    @Test func aRefusedPermissionBuildsNoStripAndKeepsTheSetting() async {
        probe.result = .denied
        let (engine, _) = await makeEngine([Self.music], permissionSettled: false)
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.waitForProbe()
        #expect(builder.makeCount == 0)
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        #expect(await apps(engine).first?.volume == 0.5)
    }

    // MARK: Row settings

    @Test func pinningAndHidingChangeNothingAboutTheSound() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppPinned(Self.musicID, true))
        await engine.apply(.setAppHidden(Self.musicID, true))
        #expect(builder.makeCount == 0)
        #expect(await apps(engine).first?.pinned == true)
        #expect(await apps(engine).first?.hidden == true)
        #expect(savedConfig.apps[Self.musicID] == AppSettings(pinned: true, hidden: true, name: "Music"))
    }

    @Test func leavingAnAppAloneStopsItsStripAndKeepsItsVolumeForLater() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppExcluded(Self.musicID, true))
        #expect(builder.sessions.first?.stopCount == 1)
        #expect(await apps(engine).first?.exclusion == .user)
        await engine.apply(.setAppExcluded(Self.musicID, false))
        #expect(builder.makeCount == 2)
        #expect(await apps(engine).first?.exclusion == nil)
        #expect(savedConfig.apps[Self.musicID]?.excluded == nil)
    }

    @Test func aCallAppCanBeControlledOnceTheUserSaysSo() async {
        let (engine, _) = await makeEngine([Self.zoom])
        await engine.apply(.setAppExcluded("us.zoom.xos", false))
        await engine.apply(.setAppVolume("us.zoom.xos", 0.5))
        #expect(builder.makeCount == 1)
        #expect(await apps(engine).first?.exclusion == nil)
        // Leaving it alone again is the default once more, with its own reason.
        await engine.apply(.setAppExcluded("us.zoom.xos", true))
        #expect(await apps(engine).first?.exclusion == .conferencing)
        #expect(savedConfig.apps["us.zoom.xos"]?.excluded == nil)
        #expect(builder.sessions.first?.stopCount == 1)
    }

    @Test func aCommandForNoAppDoesNothing() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume("", 0.5))
        #expect(savedConfig.apps.isEmpty)
        #expect(builder.makeCount == 0)
    }

    // MARK: Meters

    @Test func openingThePanelStartsMetersAndClosingStopsThem() async {
        let (engine, _) = await makeEngine([Self.music, Self.safariHelper])
        #expect(builder.makeCount == 0)
        await engine.apply(.setPanelOpen(true))
        #expect(builder.sessions.map(\.spec.kind) == [.meter, .meter])
        await engine.apply(.setPanelOpen(false))
        #expect(builder.sessions.allSatisfy { $0.stopCount == 1 })
        #expect(await engine.currentSnapshot().apps.count == 2)
    }

    @Test func metersAreReadByAppWithoutGoingThroughTheEngine() async {
        let (engine, _) = await makeEngine([Self.music, Self.safariHelper])
        await engine.apply(.setAppVolume(Self.musicID, 2))
        await engine.apply(.setPanelOpen(true))
        builder.sessions[0].reportMeter(MeterLevel(peak: 0.7, limiterReduction: 0.5))
        builder.sessions[1].reportMeter(MeterLevel(peak: 0.2))
        let levels = engine.meters.read()
        #expect(levels[Self.musicID] == MeterLevel(peak: 0.7, limiterReduction: 0.5))
        #expect(levels["com.apple.Safari"] == MeterLevel(peak: 0.2))
        #expect(levels.count == 2)

        await engine.apply(.setPanelOpen(false))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        await lingerPasses(engine)
        #expect(engine.meters.read().isEmpty)
    }

    @Test func theOutputsOwnSessionIsMeteredUnderItsOwnName() async {
        let (engine, _) = await makeEngine([Self.music], defaultOutput: "dell")
        await engine.apply(.setOutputLevel(0.5))
        builder.sessions[0].reportMeter(MeterLevel(peak: 0.3))
        #expect(engine.meters.read() == [MeterBoard.outputKey: MeterLevel(peak: 0.3)])
    }

    // MARK: Status

    @Test func theOutputStatusIgnoresAppStrips() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
    }

    @Test func aStripThatKeepsFailingIsQuarantinedAndCanBeTriedAgain() async {
        let (engine, _) = await makeEngine([Self.music])
        builder.failWith(HALError(operation: "test", status: -1))
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        for _ in 1...3 {
            clock.advance(by: .seconds(5))
            await engine.tick()
        }
        guard case .quarantined = await apps(engine).first?.status else {
            Issue.record("expected quarantine")
            return
        }
        builder.failWith(nil)
        await engine.apply(.retryApp(Self.musicID))
        #expect(await apps(engine).first?.status == .running)
    }

    @Test func retryingTheOutputLeavesAppStripsAlone() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.retrySoftwareVolume)
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
    }

    // MARK: Looking at the system

    /// Listing every process that has audio open costs about 20 ms on a real
    /// Mac (measured 2026-12-16). Events keep the picture current; the
    /// watchdog must not ask again twice a second.
    @Test func theWatchdogDoesNotScanTheSystemOnEveryRound() async {
        let (engine, hal) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        let before = hal.snapshotCount
        for _ in 1..<Engine.ticksPerRefresh { await engine.tick() }
        #expect(hal.snapshotCount == before)
        await engine.tick()
        #expect(hal.snapshotCount == before + 1)
    }

    @Test func withNothingRunningTheSystemIsScannedOnceAMinute() async {
        let (engine, hal) = await makeEngine([Self.music])
        let before = hal.snapshotCount
        for _ in 1..<Engine.ticksPerIdleRefresh { await engine.tick() }
        #expect(hal.snapshotCount == before)
        await engine.tick()
        #expect(hal.snapshotCount == before + 1)
    }

    @Test func inSilenceTheSystemIsScannedOnceAMinute() async {
        let (engine, hal) = await makeEngine([audioProcess(10, Self.musicID, name: "Music", devices: ["builtin"])])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        #expect(builder.sessions.count == 1)
        let before = hal.snapshotCount
        for _ in 1..<Engine.ticksPerIdleRefresh { await engine.tick() }
        #expect(hal.snapshotCount == before)
    }

    /// Insurance against an event that never came.
    @Test func aChangeNoEventAnnouncedIsStillNoticedWithinSeconds() async {
        let app = audioProcess(100, "com.apple.Safari", name: "Safari")
        let (engine, hal) = await makeEngine([app, Self.safariHelper])
        await engine.apply(.setAppVolume("com.apple.Safari", 0.5))
        let second = audioProcess(
            206, "com.apple.WebKit.GPU", isApp: false, playing: true, devices: ["builtin"], owner: Self.safari
        )
        hal.simulateProcesses([app, Self.safariHelper, second])
        for _ in 1...Engine.ticksPerRefresh { await engine.tick() }
        #expect(builder.sessions.first?.setProcessesCalls == [[100, 205, 206]])
    }

    // MARK: A strip lingers

    private var strips: [FakeSession] { builder.sessions.filter { $0.spec.kind == .app } }

    /// A slider dragged through 100% passes through "nothing to do". The
    /// strip stays for a moment, so that the drag does not stop and start
    /// the sound.
    @Test func aStripStaysAMomentAfterItsAppGoesBackToPlain() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        #expect(strips.count == 1)
        #expect(strips.first?.stopCount == 0)
        #expect(strips.first?.spec.gain == 1)
        // The settings are plain all the same, and are not kept.
        #expect(savedConfig.apps[Self.musicID] == nil)

        clock.advance(by: .seconds(1))
        await engine.tick()
        #expect(strips.first?.stopCount == 0)
        clock.advance(by: Engine.lingerPeriod)
        await engine.tick()
        #expect(strips.first?.stopCount == 1)
    }

    @Test func draggingThroughFullVolumeNeverRebuilds() async {
        let (engine, _) = await makeEngine([Self.music])
        for volume: Float in [0.9, 1, 1.1, 1, 0.95] {
            await engine.apply(.setAppVolume(Self.musicID, volume))
        }
        #expect(strips.count == 1)
        #expect(strips.first?.stopCount == 0)
    }

    /// "Leave it alone" means now.
    @Test func leavingAnAppAloneStopsItsStripAtOnce() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        await engine.apply(.setAppExcluded(Self.musicID, true))
        #expect(strips.first?.stopCount == 1)
    }

    /// An app that was changed again while its strip lingered keeps it.
    @Test func aStripThatIsWantedAgainIsNotStoppedLater() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        await engine.apply(.setAppVolume(Self.musicID, 0.7))
        clock.advance(by: .seconds(30))
        await engine.tick()
        #expect(strips.first?.stopCount == 0)
    }

    // MARK: Keeping a strip never builds one

    @Test func aStripThatLingeredIsNotBuiltAgainAfterSleep() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        await engine.apply(.systemWillSleep)
        clock.advance(by: .seconds(600))
        await engine.apply(.systemDidWake)
        #expect(builder.makeCount == 1)
        #expect(await apps(engine).first?.status == .inactive)
    }

    @Test func leavingAnAppAloneAndTakingItBackBuildsNoStripForAPlainApp() async {
        let (engine, _) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        await engine.apply(.setAppExcluded(Self.musicID, true))
        await engine.apply(.setAppExcluded(Self.musicID, false))
        #expect(builder.makeCount == 1)
    }

    @Test func aPlainAppThatQuitsAndComesBackGetsNoStrip() async {
        let (engine, hal) = await makeEngine([Self.music])
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        hal.simulateProcesses([])
        hal.send(.processesChanged)
        #expect(await eventually { strips.first?.stopCount == 1 })
        hal.simulateProcesses([Self.music])
        hal.send(.processesChanged)
        #expect(await eventually { await apps(engine).first?.isPlaying == true })
        #expect(builder.makeCount == 1)
        #expect(await apps(engine).first?.status == .inactive)
    }

    /// With the permission not yet known, an app at plain settings is no
    /// reason to go and ask for it again.
    @Test func aLingeringAppDoesNotAskForThePermission() async {
        probe.result = nil      // the test sound told nothing either way
        let (engine, _) = await makeEngine([Self.music], permissionSettled: false)
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.waitForProbe()
        let asked = probe.count
        #expect(asked >= 1)
        await engine.apply(.setAppVolume(Self.musicID, 1))
        clock.advance(by: .seconds(2.8))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == asked)
    }
}
