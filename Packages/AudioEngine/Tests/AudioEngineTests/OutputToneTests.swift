@testable import AudioEngine
import Foundation
import Testing

/// The equaliser and balance of a whole output: the plan, the engine and
/// the file.
@Suite struct OutputToneTests {
    private func bands(_ set: [Int: Float]) -> [Float] { (0..<Tone.bandCount).map { set[$0] ?? 0 } }
    private var bass: Tone { Tone(equalizerOn: true, bands: bands([0: 6, 1: 4])) }

    static let musicID = "com.apple.Music"
    static let music = audioProcess(10, musicID, name: "Music", playing: true, devices: ["builtin"])
    static let musicOnDell = audioProcess(10, musicID, name: "Music", playing: true, devices: ["dell"])

    static let builtInAtAnotherRate = DeviceInfo(
        uid: "builtin", name: "Speakers", transport: .builtIn, outputChannels: 2, inputChannels: 0,
        sampleRate: 44_100, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
    )

    // MARK: The plan

    private func wants(
        _ config: Config, defaultOutput: DeviceUID = "builtin", processes: [AudioProcess] = [music],
        keepingOutputs: Set<DeviceUID> = []
    ) -> [SessionSpec] {
        let snapshot = HALSnapshot(
            devices: [FakeHAL.builtIn, FakeHAL.dell, FakeHAL.headset], defaultOutput: defaultOutput,
            processes: processes
        )
        return GraphPlanner.wants(config: config, snapshot: snapshot, ownPID: 1, keepingOutputs: keepingOutputs)
    }

    /// An output with a volume of its own has no session of ours, until it
    /// is given a tone.
    @Test func aTonedOutputWithItsOwnVolumeGetsASessionAtFullGain() {
        var config = Config()
        config.outputTone = ["builtin": bass]
        let specs = wants(config)
        #expect(specs.count == 1)
        #expect(specs.first?.kind == .deviceVolume)
        #expect(specs.first?.deviceUID == "builtin")
        #expect(specs.first?.gain == 1)
        #expect(specs.first?.outputTone == bass)
        #expect(specs.first?.tone == Tone())
    }

    @Test func anOutputWhoseToneIsFlatIsLeftAlone() {
        var config = Config()
        config.outputTone = ["builtin": Tone(equalizerOn: false, bands: bands([0: 6]))]
        #expect(wants(config).isEmpty)
        // The tone of an output that is not in use means nothing.
        config.outputTone = ["dell": bass]
        #expect(wants(config).isEmpty)
    }

    @Test func softwareVolumeAndToneShareOneSession() {
        var config = Config()
        config.softwareVolume = ["dell": .init(level: 0.5, muted: false)]
        config.outputTone = ["dell": bass]
        let specs = wants(config, defaultOutput: "dell", processes: [Self.musicOnDell])
        #expect(specs.map(\.kind) == [.deviceVolume])
        #expect(specs.first?.gain == VolumeTaper.gain(forSlider: 0.5))
        #expect(specs.first?.outputTone == bass)
    }

    /// The same limit as for an app's strip.
    @Test func anOutputWithInputsOfItsOwnGetsNoTone() {
        var config = Config()
        config.outputTone = ["headset": bass]
        #expect(wants(config, defaultOutput: "headset").isEmpty)
    }

    /// An app with a strip is taken out of its output's session, so its
    /// strip has to carry the output's tone itself.
    @Test func aStripOnTheOutputInUseCarriesTheOutputsTone() {
        var config = Config()
        config.outputTone = ["builtin": bass]
        let own = Tone(balance: 0.5)
        config.apps = [Self.musicID: AppSettings(volume: 0.5, tone: own)]
        let specs = wants(config)
        #expect(specs.map(\.kind) == [.app, .deviceVolume])
        #expect(specs.first?.tone == own)
        #expect(specs.first?.outputTone == bass)
        #expect(specs.last?.processes == [10])
        #expect(specs.last?.outputTone == bass)
    }

    @Test func anAppSentToAnotherOutputCarriesThatOutputsTone() {
        var config = Config()
        let treble = Tone(equalizerOn: true, bands: bands([9: 5]))
        config.outputTone = ["builtin": bass, "dell": treble]
        config.apps = [Self.musicID: AppSettings(outputDeviceUID: "dell")]
        let strip = wants(config).first { $0.kind == .app }
        #expect(strip?.deviceUID == "dell")
        #expect(strip?.outputTone == treble)
    }

    /// An app that plays, by its own choice, to an output that is not the
    /// one in use: nothing of ours runs there for other apps, so its strip
    /// does not carry that output's tone either.
    @Test func aStripOnAnOutputThatIsNotInUseCarriesNoOutputTone() {
        var config = Config()
        config.outputTone = ["dell": bass]
        config.apps = [Self.musicID: AppSettings(volume: 0.5)]
        let specs = wants(config, processes: [Self.musicOnDell])
        #expect(specs.map(\.kind) == [.app])
        #expect(specs.first?.outputTone == Tone())
    }

    @Test func anOutputThatIsKeptKeepsItsSession() {
        let specs = wants(Config(), keepingOutputs: ["builtin"])
        #expect(specs.map(\.kind) == [.deviceVolume])
        #expect(specs.first?.gain == 1)
        #expect(specs.first?.outputTone == Tone())
        // Only the output in use, and only one that can carry a session.
        #expect(wants(Config(), keepingOutputs: ["dell"]).isEmpty)
        #expect(wants(Config(), defaultOutput: "headset", keepingOutputs: ["headset"]).isEmpty)
    }

    /// "Leave alone" means untouched. On an output with a volume of its
    /// own nothing is lost by leaving the app out of the output's session.
    @Test func anAppLeftAloneIsLeftOutOfATonedOutputWithItsOwnVolume() {
        var config = Config()
        config.outputTone = ["builtin": bass]
        config.apps = [Self.musicID: AppSettings(excluded: true)]
        let specs = wants(config)
        #expect(specs.map(\.kind) == [.deviceVolume])
        #expect(specs.first?.processes == [10])
    }

    /// Where the output's volume is ours, an app left alone still follows
    /// it (or it would play at full level), and so hears the tone as well.
    @Test func anAppLeftAloneStillFollowsAnOutputWhoseVolumeIsOurs() {
        var config = Config()
        config.softwareVolume = ["dell": .init(level: 0.5, muted: false)]
        config.outputTone = ["dell": bass]
        config.apps = [Self.musicID: AppSettings(excluded: true)]
        let specs = wants(config, defaultOutput: "dell", processes: [Self.musicOnDell])
        #expect(specs.map(\.kind) == [.deviceVolume])
        #expect(specs.first?.processes == [])
    }

    // MARK: The reconciler

    @Test func aChangeOfOutputToneReachesTheRunningSessionWithoutARebuild() async {
        let builder = FakeSessionBuilder()
        let clock = FakeClock()
        let reconciler = Reconciler(builder: builder, now: { [clock] in clock.now })
        var spec = deviceVolumeSpec()
        await reconciler.reconcile([spec])
        spec.outputTone = bass
        await reconciler.reconcile([spec])
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.setOutputToneCalls == [bass])
        #expect(await reconciler.running.first?.spec.outputTone == bass)
    }

    // MARK: The engine and the file

    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("output-tone-tests-\(UUID().uuidString)", isDirectory: true)

    private func makeEngine(
        defaultOutput: DeviceUID = "builtin", devices: [DeviceInfo]? = nil, safeMode: Bool = false
    ) async -> (Engine, FakeHAL) {
        let hal = FakeHAL(defaultOutput: defaultOutput)
        if let devices { hal.simulateDevices(devices) }
        hal.simulateProcesses([Self.music])
        let probe = FakeProbe()
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1,
            safeMode: safeMode
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        return (engine, hal)
    }

    private var savedConfig: Config { ConfigStore(directory: directory).load() }

    private func lingerPasses(_ engine: Engine) async {
        clock.advance(by: Engine.lingerPeriod + .seconds(1))
        await engine.tick()
    }

    @Test func settingTheOutputsToneStartsASessionShowsItAndKeepsIt() async {
        let (engine, _) = await makeEngine()
        #expect(await engine.currentSnapshot().outputToneAvailable)
        #expect(await engine.currentSnapshot().outputTone == Tone())

        await engine.apply(.setOutputTone(bass))
        #expect(builder.sessions.map(\.spec.kind) == [.deviceVolume])
        #expect(builder.sessions.first?.spec.outputTone == bass)
        #expect(builder.sessions.first?.spec.gain == 1)
        #expect(await engine.currentSnapshot().outputTone == bass)
        #expect(savedConfig.outputTone == ["builtin": bass])
        // The output's own volume is still its own.
        #expect(await engine.currentSnapshot().output.control == .hardware)
    }

    @Test func changingTheOutputsToneNeverRebuilds() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        let next = Tone(equalizerOn: true, bands: bands([0: 6, 1: 4, 5: -3]), balance: 0.2)
        await engine.apply(.setOutputTone(next))
        #expect(builder.makeCount == 1)
        #expect(builder.sessions.first?.setOutputToneCalls == [next])
    }

    /// An equaliser that is switched off is remembered, and not heard.
    @Test func anEqualizerThatIsOffIsKeptButNotHeard() async {
        let (engine, _) = await makeEngine()
        let off = Tone(equalizerOn: false, bands: bands([0: 6]))
        await engine.apply(.setOutputTone(off))
        #expect(builder.sessions.isEmpty)
        #expect(savedConfig.outputTone == ["builtin": off])
        #expect(await engine.currentSnapshot().outputTone == off)
    }

    /// A band dragged through the middle passes through "nothing to do":
    /// the session stays a moment, and then goes.
    @Test func aSessionThatWasOnlyThereForTheToneGoesAMomentAfterIt() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setOutputTone(Tone()))
        #expect(savedConfig.outputTone.isEmpty)
        #expect(builder.sessions.first?.stopCount == 0)
        #expect(builder.sessions.first?.setOutputToneCalls.last == Tone())

        await engine.apply(.setOutputTone(bass))
        clock.advance(by: .seconds(30))
        await engine.tick()
        #expect(builder.makeCount == 1)
        #expect(builder.sessions.first?.stopCount == 0)

        await engine.apply(.setOutputTone(Tone()))
        await lingerPasses(engine)
        #expect(builder.sessions.first?.stopCount == 1)
    }

    /// Keeping a session a moment never builds one.
    @Test func anOutputsSessionThatLingeredIsNotBuiltAgainAfterSleep() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setOutputTone(Tone()))
        await engine.apply(.systemWillSleep)
        clock.advance(by: .seconds(600))
        await engine.apply(.systemDidWake)
        #expect(builder.makeCount == 1)
    }

    @Test func anOutputThatWentAwayAndCameBackWhileLingeringGetsNoSession() async {
        let (engine, hal) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setOutputTone(Tone()))
        hal.simulateDefaultOutput("dell")
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })
        hal.simulateDefaultOutput("builtin")
        hal.send(.topologyChanged)
        #expect(await eventually { await engine.currentSnapshot().output.deviceUID == "builtin" })
        #expect(builder.makeCount == 1)
    }

    /// A session is one output at one rate. Keeping the old one must not
    /// build a new one when the rate changes.
    @Test func anOutputThatChangedItsRateWhileLingeringGetsNoNewSession() async {
        let (engine, hal) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setOutputTone(Tone()))
        let slower = Self.builtInAtAnotherRate
        hal.simulateDevices([slower, FakeHAL.dell])
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })
        #expect(builder.makeCount == 1)
    }

    /// The same for an app's strip that is being kept a moment.
    @Test func aStripThatLingersIsNotBuiltAgainAtAnotherRate() async {
        let (engine, hal) = await makeEngine()
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        await engine.apply(.setAppVolume(Self.musicID, 1))
        #expect(builder.makeCount == 1)
        let slower = Self.builtInAtAnotherRate
        hal.simulateDevices([slower, FakeHAL.dell])
        hal.send(.topologyChanged)
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })
        #expect(builder.makeCount == 1)
    }

    /// A tone still on its way when another output came into use is not
    /// that output's tone.
    @Test func aToneMeantForAnotherOutputIsDropped() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(bass, of: "dell"))
        #expect(builder.sessions.isEmpty)
        #expect(savedConfig.outputTone.isEmpty)
        #expect(await engine.currentSnapshot().outputTone == Tone())

        await engine.apply(.setOutputTone(bass, of: "builtin"))
        #expect(savedConfig.outputTone == ["builtin": bass])
    }

    /// A session that is there only for the tone can fail like any other.
    /// The panel reads this to say so, and "Try Again" starts it.
    @Test func aToneOnlySessionThatFailsIsReportedAndCanBeRetried() async {
        let (engine, _) = await makeEngine()
        builder.failWith(SessionError.unsupportedFormat("test"))
        await engine.apply(.setOutputTone(bass))
        clock.advance(by: .seconds(1))
        await engine.tick()
        clock.advance(by: .seconds(3))
        await engine.tick()
        let failed = await engine.currentSnapshot()
        guard case .quarantined = failed.softwareVolumeStatus else {
            Issue.record("expected quarantine")
            return
        }
        #expect(failed.output.control == .hardware)
        #expect(failed.outputTone == bass)

        builder.failWith(nil)
        await engine.apply(.retrySoftwareVolume)
        #expect(await engine.currentSnapshot().softwareVolumeStatus == .running)
        #expect(builder.sessions.last?.spec.outputTone == bass)
    }

    /// The same for the output's level and mute: a drag still on its way
    /// when another output came into use is not that output's.
    @Test func aLevelOrMuteMeantForAnotherOutputIsDropped() async {
        let (engine, _) = await makeEngine(defaultOutput: "dell")
        await engine.apply(.setOutputLevel(0.5))
        await engine.apply(.setOutputLevel(0.2, of: "builtin"))
        await engine.apply(.setOutputMuted(true, of: "builtin"))
        #expect(await engine.currentSnapshot().output.level == 0.5)
        #expect(await engine.currentSnapshot().output.muted == false)
        #expect(savedConfig.softwareVolume == ["dell": .init(level: 0.5, muted: false)])

        await engine.apply(.setOutputLevel(0.2, of: "dell"))
        await engine.apply(.setOutputMuted(true, of: "dell"))
        #expect(savedConfig.softwareVolume == ["dell": .init(level: 0.2, muted: true)])
    }

    @Test func withSoftwareVolumeTheSessionStaysWhenTheToneGoes() async {
        let (engine, _) = await makeEngine(defaultOutput: "dell")
        await engine.apply(.setOutputLevel(0.5))
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setOutputTone(Tone()))
        await lingerPasses(engine)
        #expect(builder.makeCount == 1)
        #expect(builder.sessions.first?.stopCount == 0)
        #expect(builder.sessions.first?.spec.gain == VolumeTaper.gain(forSlider: 0.5))
    }

    /// Each output has its own tone.
    @Test func theToneBelongsToTheOutput() async {
        let (engine, hal) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        hal.simulateDefaultOutput("dell")
        hal.send(.topologyChanged)
        #expect(await eventually { await engine.currentSnapshot().output.deviceUID == "dell" })
        #expect(await engine.currentSnapshot().outputTone == Tone())
        #expect(await eventually { builder.sessions.first?.stopCount == 1 })

        hal.simulateDefaultOutput("builtin")
        hal.send(.topologyChanged)
        #expect(await eventually { await engine.currentSnapshot().outputTone == bass })
        #expect(await eventually { builder.makeCount == 2 })
    }

    @Test func anOutputWithInputsOfItsOwnCannotHaveATone() async {
        let (engine, _) = await makeEngine(
            defaultOutput: "headset", devices: [FakeHAL.builtIn, FakeHAL.headset]
        )
        #expect(await !engine.currentSnapshot().outputToneAvailable)
        await engine.apply(.setOutputTone(bass))
        #expect(builder.sessions.isEmpty)
        #expect(savedConfig.outputTone.isEmpty)
    }

    @Test func inSafeModeTheOutputHasNoTone() async {
        let (engine, _) = await makeEngine(safeMode: true)
        #expect(await !engine.currentSnapshot().outputToneAvailable)
        await engine.apply(.setOutputTone(bass))
        #expect(builder.sessions.isEmpty)
    }

    @Test func valuesOutOfRangeAreBroughtIn() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(Tone(equalizerOn: true, bands: [99, .nan], balance: 4)))
        let kept = savedConfig.outputTone["builtin"]
        #expect(kept?.bands == [12, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(kept?.balance == 1)
    }

    @Test func anAppsStripOnATonedOutputCarriesBothTones() async {
        let (engine, _) = await makeEngine()
        await engine.apply(.setOutputTone(bass))
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        let strip = builder.sessions.first { $0.spec.kind == .app }
        #expect(strip?.spec.outputTone == bass)
        // A change of the output's tone reaches the strip as well.
        let next = Tone(balance: -0.4)
        await engine.apply(.setOutputTone(next))
        #expect(strip?.setOutputToneCalls == [next])
        #expect(builder.makeCount == 2)
    }

    // MARK: The file

    @Test func theToneOfAnOutputIsReadBack() throws {
        var config = Config()
        config.outputTone = ["dell": bass]
        let store = ConfigStore(directory: directory)
        try store.save(config)
        #expect(store.load().outputTone == ["dell": bass])
    }

    @Test func aFileWithoutOutputTonesIsReadAsHavingNone() throws {
        let json = #"{"version": 3, "softwareVolume": {"dell": {"level": 0.5, "muted": false}}}"#
        let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(config.outputTone.isEmpty)
        #expect(config.softwareVolume["dell"]?.level == 0.5)
    }

    @Test func oneUnreadableOutputToneCostsOnlyItself() throws {
        let json = #"""
        {"version": 3, "outputTone": {"dell": {"equalizerOn": true, "bands": [6,0,0,0,0,0,0,0,0,0], "preamp": 0, "balance": 0}, "builtin": "nonsense"}}
        """#
        let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(config.outputTone.keys.sorted() == ["dell"])
        #expect(config.outputTone["dell"]?.bands.first == 6)
    }
}
