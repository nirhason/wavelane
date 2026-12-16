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
        #expect(await makeEngine(FakeHAL()).coreABIVersion == 4)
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
        for _ in 1...10 { hal.send(.levelsChanged) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(hal.snapshotCount == before + 1)
        withExtendedLifetime(engine) {}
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
        #expect(probe.count == 1)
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
        #expect(await engine.currentSnapshot().capturePermission == .denied)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
        #expect(builder.sessions.allSatisfy { $0.stopCount == 1 })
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
        hal.send(.serviceRestarted)
        #expect(await eventually { builder.makeCount == 2 })
        // The IDs the old session held are stale: nothing is called on them.
        #expect(builder.sessions[0].abandonCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
    }

    @Test func sleepStopsSessionsAndWakeRebuilds() async {
        let engine = await makeEngine(FakeHAL(defaultOutput: "dell"))
        await engine.apply(.setOutputLevel(0.4))
        await engine.apply(.systemWillSleep)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .inactive)
        await engine.apply(.systemDidWake)
        #expect(builder.makeCount == 2)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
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
