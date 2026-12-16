@testable import AudioEngine
import Foundation
import Testing

@Suite struct EngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("engine-tests-\(UUID().uuidString)", isDirectory: true)

    /// `permissionSettled`: most tests are not about the permission, so the
    /// engine they get has already asked and been told "granted".
    private func makeEngine(_ hal: FakeHAL, permissionSettled: Bool = true) async -> Engine {
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(30),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }
        )
        await engine.start()
        if permissionSettled {
            await engine.apply(.requestCapturePermission)
            await engine.waitForProbe()
        }
        return engine
    }

    private var savedConfig: Config { ConfigStore(directory: directory).load() }

    /// Another app starts playing, and the system says so, as it does.
    private func otherAudioStarts(on devices: Set<DeviceUID>, _ hal: FakeHAL) async {
        let before = hal.snapshotCount
        hal.simulateOtherAudio(on: devices)
        hal.send(.processesChanged)
        #expect(await eventually { hal.snapshotCount > before })
    }

    @Test func reportsTheLinkedCoreABI() async {
        #expect(await makeEngine(FakeHAL()).coreABIVersion == 6)
    }

    @Test func firstSnapshotReflectsTheHAL() async {
        let snapshot = await makeEngine(FakeHAL(), permissionSettled: false).currentSnapshot()
        #expect(snapshot.devices.map(\.uid) == ["builtin", "dell", "mic"])
        #expect(snapshot.output == EndpointState(deviceUID: "builtin", level: 0.5, muted: false, control: .hardware))
        #expect(snapshot.input == EndpointState(deviceUID: "mic", level: 0.5, muted: false, control: .hardware))
        #expect(snapshot.systemOutputUID == "builtin")
        #expect(snapshot.capturePermission == .notRequested)
        #expect(snapshot.softwareVolumeStatus == .inactive)
        #expect(snapshot.superVolumeKeysEnabled)
    }

    @Test func outputLevelOnHardwareDeviceGoesToTheHAL() async {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        #expect(hal.levelCalls == [.init(level: 0.4, uid: "builtin", scope: .output)])
        #expect(builder.makeCount == 0)
        #expect(await engine.currentSnapshot().output.level == 0.4)
    }

    @Test func outputLevelOnSoftwareDeviceBuildsASession() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.spec.gain == VolumeTaper.gain(forSlider: 0.4))
        #expect(savedConfig.softwareVolume["dell"] == .init(level: 0.4, muted: false))
        #expect(hal.levelCalls.isEmpty)
        let snapshot = await engine.currentSnapshot()
        #expect(snapshot.output == EndpointState(deviceUID: "dell", level: 0.4, muted: false, control: .software))
        #expect(snapshot.softwareVolumeStatus == .running)
    }

    @Test func returningToFullLevelStopsTheSession() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.setOutputLevel(1))
        #expect(builder.sessions.first?.stopCount == 1)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
    }

    @Test func stepUsesSixteenthsAndClamps() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.5))
        await engine.apply(.stepOutputLevel(1, fine: false))
        #expect(await engine.currentSnapshot().output.level == 0.5625)
        await engine.apply(.setOutputLevel(1))
        await engine.apply(.stepOutputLevel(1, fine: false))
        #expect(await engine.currentSnapshot().output.level == 1)
        await engine.apply(.stepOutputLevel(-1, fine: true))
        #expect(await engine.currentSnapshot().output.level == 1 - 1.0 / 64)
        await engine.apply(.setOutputLevel(0))
        await engine.apply(.stepOutputLevel(-1, fine: false))
        #expect(await engine.currentSnapshot().output.level == 0)
    }

    @Test func toggleMuteOnSoftwareDeviceKeepsLevel() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.5))
        await engine.apply(.toggleOutputMute)
        let snapshot = await engine.currentSnapshot()
        #expect(snapshot.output.muted)
        #expect(snapshot.output.level == 0.5)
        #expect(builder.sessions.first?.spec.gain == 0)
        await engine.apply(.toggleOutputMute)
        #expect(builder.sessions.first?.spec.gain == VolumeTaper.gain(forSlider: 0.5))
        #expect(builder.makeCount == 1)
    }

    @Test func mutingAtFullLevelBuildsASilentSession() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputMuted(true))
        #expect(builder.sessions.first?.spec.gain == 0)
        #expect(await engine.currentSnapshot().output == EndpointState(deviceUID: "dell", level: 1, muted: true, control: .software))
    }

    @Test func settingALevelUnmutes() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputMuted(true))
        await engine.apply(.setOutputLevel(0.3))
        #expect(await engine.currentSnapshot().output.muted == false)
    }

    @Test func muteOnHardwareDeviceGoesToTheHAL() async {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        await engine.apply(.toggleOutputMute)
        #expect(hal.muteCalls == [.init(muted: true, uid: "builtin", scope: .output)])
        #expect(await engine.currentSnapshot().output.muted)
    }

    @Test func inputLevelAndMuteGoToTheHAL() async {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        await engine.apply(.setInputLevel(0.8))
        await engine.apply(.setInputMuted(true))
        #expect(hal.levelCalls == [.init(level: 0.8, uid: "mic", scope: .input)])
        #expect(hal.muteCalls == [.init(muted: true, uid: "mic", scope: .input)])
        #expect(await engine.currentSnapshot().input == EndpointState(deviceUID: "mic", level: 0.8, muted: true, control: .hardware))
    }

    @Test func selectDeviceSetsTheDefaultAndReplans() async {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        await engine.apply(.selectDevice("dell", role: .output))
        #expect(hal.currentDefaultOutput == "dell")
        #expect(await engine.currentSnapshot().output == EndpointState(deviceUID: "dell", level: 1, muted: false, control: .software))
    }

    @Test func savedConfigIsAppliedAtStart() async throws {
        var config = Config()
        config.softwareVolume["dell"] = .init(level: 0.4, muted: false)
        try ConfigStore(directory: directory).save(config)
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        #expect(builder.makeCount == 1)
        #expect(await engine.currentSnapshot().output.level == 0.4)
    }

    @Test func topologyEventReplans() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        hal.simulateDefaultOutput("builtin")
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })
        #expect(await eventually { await engine.currentSnapshot().output.control == .hardware })
    }

    @Test func eventsAreDebounced() async throws {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)       // must stay alive: its tasks hold it weakly
        let before = hal.snapshotCount
        for _ in 1...10 { hal.send(.processesChanged) }
        try await Task.sleep(for: .milliseconds(200))
        // The first at once, the rest together.
        #expect((1...2).contains(hal.snapshotCount - before))
        withExtendedLifetime(engine) {}
    }

    /// Looking at everything costs about 20 ms, and a slider being dragged
    /// sends several of these a second.
    @Test func aVolumeChangeReadsOnlyTheVolumes() async throws {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        let before = hal.snapshotCount
        try hal.setHardwareLevel(0.9, deviceUID: "builtin", scope: .output)
        hal.send(.levelsChanged)
        #expect(await eventually { await engine.currentSnapshot().output.level == 0.9 })
        await engine.apply(.setOutputLevel(0.3))
        #expect(await engine.currentSnapshot().output.level == 0.3)
        #expect(hal.snapshotCount == before)
    }

    /// An output the user moved to plays at full level until its session
    /// runs, so the first event is not kept waiting.
    @Test func theFirstEventAfterAQuietSpellIsAnsweredAtOnce() async throws {
        let hal = FakeHAL()
        var config = Config()
        config.softwareVolume["dell"] = .init(level: 0.2, muted: false)
        try ConfigStore(directory: directory).save(config)
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .seconds(30),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        hal.simulateDefaultOutput("dell")
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.count == 1 })
    }

    /// A device caught halfway through appearing is looked at once more,
    /// also when no further event comes.
    @Test func aDeviceThatIsNotReadyAtTheFirstLookIsTriedAgain() async {
        let hal = FakeHAL()
        let engine = await makeEngine(hal)
        await engine.apply(.selectDevice("dell", role: .output))
        await engine.apply(.setOutputLevel(0.2))
        await engine.apply(.selectDevice("builtin", role: .output))
        builder.failWith(SessionError.unsupportedFormat("not ready"))
        let attempts = builder.makeCount
        hal.simulateDefaultOutput("dell")
        hal.send(.topologyChanged)
        #expect(await eventually { builder.makeCount == attempts + 1 })
        builder.failWith(nil)
        #expect(await eventually { await engine.currentSnapshot().softwareVolumeStatus == .running })
    }

    @Test func theSessionOfAChosenOutputRunsBeforeTheSoundMovesThere() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.2))
        await engine.apply(.selectDevice("builtin", role: .output))
        #expect(builder.makeCount == 1)
        let runningAtTheSwitch = Counter()
        hal.whenDefaultIsSet { [builder] in
            if builder.sessions.count == 2, builder.sessions[1].stopCount == 0 { runningAtTheSwitch.increment() }
        }
        await engine.apply(.selectDevice("dell", role: .output))
        #expect(runningAtTheSwitch.value == 1)
        #expect(builder.makeCount == 2)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// The system may take a moment to move. The session made ready for the
    /// new output waits for it, and goes if the move never comes.
    @Test func aChosenOutputThatIsSlowToTakeOverKeepsItsSessionReady() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.2))
        await engine.apply(.selectDevice("builtin", role: .output))
        hal.simulateSlowSwitching(true)
        await engine.apply(.selectDevice("dell", role: .output))
        #expect(builder.sessions[1].stopCount == 0)
        #expect(await engine.currentSnapshot().output.deviceUID == "builtin")
        hal.simulateDefaultOutput("dell")
        hal.send(.topologyChanged)
        #expect(await eventually { await engine.currentSnapshot().softwareVolumeStatus == .running })
        #expect(builder.makeCount == 2)
        // Let the answers to that event come to an end.
        try? await Task.sleep(for: .milliseconds(150))

        hal.simulateSlowSwitching(false)
        await engine.apply(.selectDevice("builtin", role: .output))
        hal.simulateSlowSwitching(true)
        await engine.apply(.selectDevice("dell", role: .output))
        #expect(builder.makeCount == 3)
        #expect(builder.sessions.last?.stopCount == 0)
        clock.advance(by: Engine.expectedPeriod)
        await engine.tick()
        #expect(builder.sessions.last?.stopCount == 1)
    }

    /// "The system gave no answer" used to be taken for "nothing is there".
    @Test func aFailedLookAtTheSystemStopsNothing() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        hal.simulateFailingLooks(true)
        let before = hal.snapshotCount
        hal.send(.topologyChanged)
        #expect(await eventually { hal.snapshotCount >= before + 2 })
        await engine.tick()
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await engine.currentSnapshot().output.deviceUID == "dell")
        // And it is tried again soon, not at the next regular look.
        hal.simulateFailingLooks(false)
        hal.simulateDefaultOutput("builtin")
        await engine.tick()
        #expect(await engine.currentSnapshot().output.deviceUID == "builtin")
    }

    @Test func anEngineThatCouldNotLookAtTheStartLooksAgain() async {
        let hal = FakeHAL(defaultOutput: "dell")
        hal.simulateFailingLooks(true)
        let engine = await makeEngine(hal)
        #expect(await engine.currentSnapshot().devices.isEmpty)
        hal.simulateFailingLooks(false)
        await engine.tick()
        #expect(await engine.currentSnapshot().devices.count == 3)
    }

    @Test func deniedPermissionProducesNoSpecAndReportsDenied() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        builder.failWith(SessionError.permissionDenied)
        await engine.apply(.setOutputLevel(0.4))
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
        #expect(builder.makeCount == 1)
        await engine.apply(.setOutputLevel(0.3))
        await engine.tick()
        #expect(builder.makeCount == 1)
    }

    @Test func permissionIsSettledBeforeTheFirstSessionIsBuilt() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"), permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        #expect(builder.makeCount == 0)
        await engine.waitForProbe()
        #expect(probe.count == 1)
        #expect(probe.recheckCount == 0)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(builder.makeCount == 1)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// A refused tap runs, mutes what it taps and delivers silence, so the
    /// session must not be started at all.
    @Test func deniedProbeMeansNoSessionIsEverBuilt() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"), permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
        await engine.apply(.setOutputLevel(0.3))
        clock.advance(by: .seconds(120))
        await engine.tick()
        await engine.waitForProbe()
        // Asked quietly a second time, in case the first answer was wrong,
        // and then not again.
        #expect(probe.count == 2)
        clock.advance(by: .seconds(120))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 2)
        #expect(builder.makeCount == 0)
    }

    @Test func permissionIsProbedOnlyOnce() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"), permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        await engine.waitForProbe()
        await engine.apply(.setOutputLevel(0.3))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 1)
    }

    /// The system's prompt can stay on screen for as long as the user likes.
    @Test func aProbeThatNeverAnswersLeavesTheEngineResponsive() async {
        probe.neverAnswers = true
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal, permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        #expect(await engine.currentSnapshot().capturePermission == .requesting)
        #expect(await engine.currentSnapshot().output.level == 0.4)
        #expect(builder.makeCount == 0)

        await engine.apply(.selectDevice("builtin", role: .output))
        await engine.apply(.setOutputLevel(0.2))
        await engine.tick()
        #expect(await engine.currentSnapshot().output.deviceUID == "builtin")
        #expect(hal.levelCalls.last == .init(level: 0.2, uid: "builtin", scope: .output))
        // The probe runs beside the engine, so it may only just have begun.
        #expect(await eventually { probe.count == 1 })
    }

    /// "Could not tell" must not start a session that might mute everything
    /// and play silence; it is asked again later, less and less often.
    @Test func anInconclusiveProbeBuildsNothingAndIsAskedAgainLater() async {
        probe.result = nil
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"), permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        await engine.waitForProbe()
        #expect(builder.makeCount == 0)
        #expect(await engine.currentSnapshot().capturePermission == .notRequested)

        await engine.apply(.setOutputLevel(0.3))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 1)

        clock.advance(by: .seconds(2))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 2)

        clock.advance(by: .seconds(2))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 2)

        probe.result = .granted
        clock.advance(by: .seconds(2))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 3)
        #expect(builder.makeCount == 1)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func noProbeWhileNothingNeedsCapturing() async {
        let engine = await makeEngine(FakeHAL(), permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        await engine.waitForProbe()
        #expect(probe.count == 0)
        #expect(await engine.currentSnapshot().capturePermission == .notRequested)
    }

    /// A permission taken away while running looks like this: the session
    /// runs, mutes the other apps, and captures silence.
    @Test func aSilenceRebuildChecksThePermissionAgainAndStopsIfRefused() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await otherAudioStarts(on: ["dell"], hal)
        probe.result = .denied
        await engine.tick()
        for second in 1...6 {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: 0)
            await engine.tick()
        }
        await engine.waitForProbe()
        #expect(probe.recheckCount == 1)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        clock.advance(by: Engine.doubtPeriod)
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.recheckCount == 2)
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
        #expect(builder.sessions.allSatisfy { $0.stopCount == 1 })
    }

    /// One wrong answer, on a busy Mac say, used to turn everything off
    /// until the app was started again.
    @Test func oneRefusalAloneChangesNothing() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await otherAudioStarts(on: ["dell"], hal)
        probe.result = .denied
        await engine.tick()
        for second in 1...6 {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: 0)
            await engine.tick()
        }
        await engine.waitForProbe()
        probe.result = .granted
        clock.advance(by: Engine.doubtPeriod)
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.recheckCount == 2)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
        clock.advance(by: Engine.doubtPeriod)
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.recheckCount == 2)
    }

    /// A doubt from before the sound, or from before sleep, counts no more.
    @Test func capturedSoundSettlesADoubt() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await otherAudioStarts(on: ["dell"], hal)
        probe.result = .denied
        await engine.tick()
        for second in 1...6 {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: 0)
            await engine.tick()
        }
        await engine.waitForProbe()
        #expect(probe.recheckCount == 1)
        builder.sessions.last?.report(callbacks: 900, inputPeak: 0.3)
        await engine.tick()
        clock.advance(by: Engine.doubtPeriod)
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.recheckCount == 1)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
    }

    /// Two wrong answers in a row are not for good either.
    @Test func aPermissionThatWasLostIsLookedForAgain() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await otherAudioStarts(on: ["dell"], hal)
        probe.result = .denied
        await engine.tick()
        for second in 1...10 {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: 0)
            await engine.tick()
            await engine.waitForProbe()
        }
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        probe.result = .granted
        clock.advance(by: .seconds(60))
        await engine.tick()
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// Nothing needed it just when the check was due.
    @Test func aQuietCheckWaitsUntilSomethingNeedsThePermission() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        clock.advance(by: .seconds(60))
        await engine.tick()
        await engine.waitForProbe()
        #expect(probe.count == 1)
        probe.result = .granted
        await engine.apply(.setOutputLevel(0.4))
        await engine.tick()
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// The user goes to System Settings, allows it, and opens the panel.
    @Test func openingThePanelNoticesThatThePermissionWasGranted() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        probe.result = .granted
        clock.advance(by: Engine.probeSpacing)
        await engine.apply(.setPanelOpen(true))
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func wakingNoticesThatThePermissionWasGranted() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        probe.result = .granted
        await engine.apply(.systemDidWake)
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func aRecheckThatStillCapturesChangesNothing() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await otherAudioStarts(on: ["dell"], hal)
        await engine.tick()
        for second in 1...6 {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: 0)
            await engine.tick()
        }
        await engine.waitForProbe()
        #expect(probe.recheckCount == 1)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// See `DeviceInfo.supportsSoftwareVolume`.
    @Test func anOutputWithItsOwnInputsGetsNoSoftwareVolume() async {
        let hal = FakeHAL(defaultOutput: "headset")
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.headset, FakeHAL.mic])
        let engine = await makeEngine(hal, permissionSettled: false)
        await engine.apply(.setOutputLevel(0.4))
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().output.control == .unavailable)
        #expect(savedConfig.softwareVolume["headset"] == nil)
        #expect(probe.count == 0)
        #expect(builder.makeCount == 0)
    }

    @Test func failedBuildIsRetriedOnTheNextTick() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        builder.failWith(SessionError.unsupportedFormat("test"))
        await engine.apply(.setOutputLevel(0.4))
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .recovering)
        builder.failWith(nil)
        await engine.tick()
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .recovering)
        clock.advance(by: .seconds(1))
        await engine.tick()
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func retryLiftsQuarantine() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        builder.failWith(SessionError.unsupportedFormat("test"))
        await engine.apply(.setOutputLevel(0.4))
        clock.advance(by: .seconds(1))
        await engine.tick()
        clock.advance(by: .seconds(3))
        await engine.tick()
        guard case .quarantined = await engine.currentSnapshot().softwareVolumeStatus else {
            Issue.record("expected quarantine")
            return
        }
        builder.failWith(nil)
        await engine.apply(.retrySoftwareVolume)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func serviceRestartStopsEverythingThenReplans() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        builder.simulateServiceRestart()
        hal.send(.serviceRestarted)
        #expect(await eventually { builder.makeCount == 2 })
        // The IDs the old session held are stale: nothing is called on them.
        #expect(builder.sessions[0].abandonCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// The service restarted during sleep, and the news of it comes after
    /// the news of waking up.
    @Test func aRestartHeardOfAfterWakingLeavesTheNewSessionAlone() async throws {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        builder.simulateServiceRestart()
        await engine.apply(.systemDidWake)
        hal.send(.serviceRestarted)
        try await Task.sleep(for: .milliseconds(200))
        #expect(builder.makeCount == 2)
        #expect(builder.sessions.map(\.stopCount) == [0, 0])
        #expect(builder.sessions.map(\.abandonCount) == [1, 0])
        await engine.apply(.setOutputLevel(1))
        #expect(builder.sessions[1].stopCount == 1)
    }

    /// For a moment the output says it has no channels. Everything would
    /// play at full level until the next look.
    @Test func anOutputThatIsNotWholeForAMomentKeepsItsSession() async throws {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        let half = DeviceInfo(
            uid: "dell", name: "DELL", transport: .displayPort, outputChannels: 0, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
        )
        let before = hal.snapshotCount
        hal.simulateDevices([FakeHAL.builtIn, half, FakeHAL.mic])
        hal.send(.topologyChanged)
        #expect(await eventually { hal.snapshotCount > before })
        hal.simulateDevices([FakeHAL.builtIn, FakeHAL.dell, FakeHAL.mic])
        try await Task.sleep(for: .milliseconds(200))
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// A build that fails changes the list of devices twice. The engine must
    /// not go on answering its own attempts.
    @Test func eventsWithoutEndDoNotMeanAttemptsWithoutEnd() async throws {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        builder.failWith(SessionError.unsupportedFormat("never"))
        await engine.apply(.setOutputLevel(0.4))
        for _ in 1...100 {
            hal.send(.topologyChanged)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(builder.makeCount < 10)
        withExtendedLifetime(engine) {}
    }

    /// The output was given up on while the audio service was down. When it
    /// is back the devices are the same as ever, and that must be enough.
    @Test func aQuarantineEndsWhenTheSystemCanBeReadAgain() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        hal.simulateFailingLooks(true)
        builder.failWith(SessionError.unsupportedFormat("down"))
        builder.simulateServiceRestart()
        hal.send(.serviceRestarted)
        #expect(await eventually { builder.sessions[0].abandonCount == 1 })
        for _ in 1...12 {
            clock.advance(by: .milliseconds(500))
            await engine.tick()
        }
        hal.simulateFailingLooks(false)
        await engine.tick()
        // The output itself takes a little longer to come back.
        for _ in 1...4 {
            clock.advance(by: .milliseconds(500))
            await engine.tick()
        }
        builder.failWith(nil)
        clock.advance(by: .seconds(3))
        await engine.tick()
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    /// The watchdog's rounds go on in the middle of a change of devices.
    /// They must not decide what the engine itself has put off.
    @Test func aRoundOfTheWatchdogDuringAChangeStopsNothing() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(300),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        await engine.apply(.setOutputLevel(0.4))
        builder.failWith(SessionError.unsupportedFormat("settling"))
        hal.simulateDevices([FakeHAL.builtIn, Self.dellAt44, FakeHAL.mic])
        hal.send(.topologyChanged)
        #expect(await eventually { builder.makeCount == 2 })
        await engine.tick()
        await engine.apply(.setOutputLevel(0.3))
        #expect(builder.sessions[0].stopCount == 0)
        builder.failWith(nil)
        #expect(await eventually { builder.sessions[0].stopCount == 1 })
        #expect(builder.sessions.last?.spec.sampleRate == 44_100)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    static let dellAt44 = DeviceInfo(
        uid: "dell", name: "DELL", transport: .displayPort, outputChannels: 2, inputChannels: 0,
        sampleRate: 44_100, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
    )

    @Test func anOutputThatWakesAtAnotherRateKeepsItsSessionUntilTheNewOneRuns() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        hal.simulateDevices([FakeHAL.builtIn, Self.dellAt44, FakeHAL.mic])
        builder.failWith(SessionError.unsupportedFormat("still waking"))
        await engine.apply(.systemDidWake)
        #expect(builder.sessions[0].stopCount == 0)
        builder.failWith(nil)
        #expect(await eventually { builder.sessions.count == 2 && builder.sessions[0].stopCount == 1 })
    }

    /// Stopped before the Mac is silent, a session lets whatever is playing
    /// through at full level.
    @Test func sleepLeavesTheSessionsAndWakeReplacesThem() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        #expect(builder.sessions[0].stopCount == 0)
        builder.events.clear()
        await engine.apply(.systemDidWake)
        #expect(builder.events.all == ["start deviceVolume:dell []", "stop deviceVolume:dell"])
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func aSessionThatCannotBeReplacedAfterSleepStays() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        builder.failWith(SessionError.unsupportedFormat("still waking"))
        await engine.apply(.systemDidWake)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func anOutputThatWentAwayDuringSleepLosesItsSession() async {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        hal.simulateDefaultOutput("builtin")
        await engine.apply(.systemDidWake)
        #expect(await eventually { builder.sessions[0].stopCount == 1 })
        #expect(builder.makeCount == 1)
    }

    @Test func eventsWhileAsleepDoNotRebuild() async throws {
        let hal = FakeHAL(defaultOutput: "dell")
        let engine = await makeEngine(hal)
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        hal.send(.topologyChanged)
        try await Task.sleep(for: .milliseconds(150))
        await engine.tick()
        #expect(builder.makeCount == 1)
    }

    @Test func requestingPermissionRunsTheProbeWithoutBuildingASession() async {
        let engine = await makeEngine(FakeHAL(), permissionSettled: false)
        await engine.apply(.requestCapturePermission)
        #expect(await engine.currentSnapshot().capturePermission == .requesting)
        await engine.waitForProbe()
        #expect(probe.count == 1)
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(builder.makeCount == 0)
    }

    @Test func deniedProbeReportsDenied() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL())
        #expect(await engine.currentSnapshot().capturePermission == .denied)
    }

    @Test func anInconclusiveRequestKeepsThePreviousAnswer() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL())
        probe.result = nil
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().capturePermission == .denied)
    }

    @Test func checkingAgainAfterADenialStartsTheWaitingSession() async {
        probe.result = .denied
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        #expect(builder.makeCount == 0)
        probe.result = .granted
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        #expect(await engine.currentSnapshot().capturePermission == .granted)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
        #expect(builder.sessions.first?.spec.gain == VolumeTaper.gain(forSlider: 0.4))
    }

    @Test func requestingPermissionLeavesARunningSessionAlone() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        #expect(probe.count == 1)
        #expect(builder.makeCount == 1)
        #expect(builder.sessions.first?.stopCount == 0)
    }

    @Test func unchangedStateEmitsNoSnapshot() async throws {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        let received = Counter()
        let listener = Task {
            for await _ in engine.snapshots { received.increment() }
        }
        defer { listener.cancel() }
        #expect(await eventually { received.value == 1 })     // the replayed latest
        await engine.apply(.setOutputLevel(0.4))
        #expect(await eventually { received.value >= 2 })
        try await Task.sleep(for: .milliseconds(50))
        let settled = received.value
        await engine.apply(.setOutputLevel(0.4))
        await engine.tick()
        try await Task.sleep(for: .milliseconds(50))
        #expect(received.value == settled)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }
}
