@testable import AudioEngine
import Foundation
import Testing

/// The equaliser and the balance of one app: the values, the plan, the
/// engine and the file.
@Suite struct ToneTests {
    private func bands(_ set: [Int: Float]) -> [Float] { (0..<Tone.bandCount).map { set[$0] ?? 0 } }

    // MARK: The values

    @Test func aNewToneChangesNothing() {
        let tone = Tone()
        #expect(tone.isFlat)
        #expect(tone.bands == [Float](repeating: 0, count: 10))
        #expect(tone.applied == Tone())
    }

    @Test func anEqualizerThatIsOffIsRememberedButNotHeard() {
        let tone = Tone(equalizerOn: false, bands: bands([3: 6]), preamp: -3)
        #expect(tone.isFlat)
        #expect(tone.applied == Tone())
        #expect(tone != Tone())
        #expect(!Tone(equalizerOn: true, bands: bands([3: 6])).isFlat)
        #expect(!Tone(balance: -0.5).isFlat)
        // Balance is heard whether the equaliser is on or not.
        #expect(Tone(equalizerOn: false, bands: bands([3: 6]), balance: 0.5).applied == Tone(balance: 0.5))
    }

    @Test func valuesOutOfRangeAreBroughtIn() {
        let tone = Tone(equalizerOn: true, bands: [99, -99, .nan, 3], preamp: .infinity, balance: -7).sanitized()
        #expect(tone.bands == [12, -12, 0, 3, 0, 0, 0, 0, 0, 0])
        #expect(tone.preamp == 12)
        #expect(tone.balance == -1)
        #expect(Tone(bands: [Float](repeating: 1, count: 30), balance: .nan).sanitized().bands.count == 10)
        #expect(Tone(balance: .nan).sanitized().balance == 0)
    }

    @Test func theBandsAreTheCoresBands() {
        #expect(Tone.bandFrequencies == [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
    }

    @Test func theCurveIsWhatTheCoreSays() {
        let tone = Tone(equalizerOn: true, bands: bands([5: 6]))
        #expect(abs(tone.response(at: 1000) - Float(pow(10, 6.0 / 20))) < 0.01)
        #expect(abs(tone.response(at: 40) - 1) < 0.02)
        // Off, the curve is a straight line.
        #expect(Tone(equalizerOn: false, bands: bands([5: 6])).response(at: 1000) == 1)
    }

    // MARK: The plan

    static let music = AppPlanningTests.music

    private func plan(_ settings: AppSettings) -> [SessionSpec] {
        var config = Config()
        config.apps = ["com.apple.Music": settings]
        let snapshot = HALSnapshot(
            devices: [AppPlanningTests.builtIn, AppPlanningTests.dell], defaultOutput: "builtin",
            processes: [Self.music]
        )
        return GraphPlanner.plan(config: config, snapshot: snapshot, permission: .granted, ownPID: 1)
    }

    @Test func anAppWithAnEqualizerGetsAStripEvenAtFullVolume() {
        let tone = Tone(equalizerOn: true, bands: bands([0: 4]))
        let specs = plan(AppSettings(tone: tone))
        #expect(specs.count == 1)
        #expect(specs.first?.gain == 1)
        #expect(specs.first?.tone == tone)
    }

    @Test func anAppWhoseEqualizerIsOffIsLeftAlone() {
        #expect(plan(AppSettings(tone: Tone(equalizerOn: false, bands: bands([0: 4])))).isEmpty)
    }

    @Test func balanceAloneIsEnoughForAStrip() {
        #expect(plan(AppSettings(tone: Tone(balance: 0.3))).map(\.tone.balance) == [0.3])
    }

    @Test func aStripCarriesOnlyWhatIsHeard() {
        let specs = plan(AppSettings(volume: 0.5, tone: Tone(equalizerOn: false, bands: bands([0: 4]))))
        #expect(specs.map(\.tone) == [Tone()])
    }

    // MARK: The reconciler

    @Test func aChangeOfToneReachesTheRunningSessionWithoutARebuild() async {
        let builder = FakeSessionBuilder()
        let clock = FakeClock()
        let reconciler = Reconciler(builder: builder, now: { [clock] in clock.now })
        var spec = appSpec()
        await reconciler.reconcile([spec])
        spec.tone = Tone(equalizerOn: true, bands: bands([2: -5]), balance: 0.25)
        await reconciler.reconcile([spec])
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.setToneCalls == [spec.tone])
        #expect(await reconciler.running.first?.spec.tone == spec.tone)
    }

    @Test func aSessionIsBuiltWithItsTone() async {
        let builder = FakeSessionBuilder()
        let clock = FakeClock()
        let reconciler = Reconciler(builder: builder, now: { [clock] in clock.now })
        var spec = appSpec()
        spec.tone = Tone(balance: -1)
        await reconciler.reconcile([spec])
        #expect(builder.sessions.first?.spec.tone == Tone(balance: -1))
    }

    // MARK: The engine and the file

    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tone-tests-\(UUID().uuidString)", isDirectory: true)

    let clock = FakeClock()

    private func makeEngine(_ builder: FakeSessionBuilder) async -> Engine {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateProcesses([Self.music])
        let probe = FakeProbe()
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: directory),
            now: { [clock] in clock.now }, debounce: .milliseconds(20),
            watchdogInterval: nil, permissionProbe: { [probe] in await probe.run($0) }, ownPID: 1
        )
        await engine.start()
        await engine.apply(.requestCapturePermission)
        await engine.waitForProbe()
        return engine
    }

    @Test func settingAToneStartsAStripShowsItAndKeepsIt() async {
        let builder = FakeSessionBuilder()
        let engine = await makeEngine(builder)
        let tone = Tone(equalizerOn: true, bands: bands([9: 12]), preamp: -2, balance: 0.5)
        await engine.apply(.setAppTone("com.apple.Music", tone))
        #expect(builder.sessions.map(\.spec.tone) == [tone])
        #expect(await engine.currentSnapshot().apps.first?.tone == tone)
        #expect(ConfigStore(directory: directory).load().apps["com.apple.Music"]?.tone == tone)

        // Dragging a band changes the running strip.
        var next = tone
        next.bands[9] = 3
        await engine.apply(.setAppTone("com.apple.Music", next))
        #expect(builder.sessions.count == 1)
        #expect(builder.sessions.first?.setToneCalls == [next])

        // Back to nothing: the strip goes and the app is left alone again.
        await engine.apply(.setAppTone("com.apple.Music", Tone()))
        #expect(ConfigStore(directory: directory).load().apps["com.apple.Music"] == nil)
        #expect(builder.sessions.first?.setToneCalls.last == Tone())
        // A moment later, so that dragging a band through the middle does
        // not stop and start the sound.
        clock.advance(by: Engine.lingerPeriod + .seconds(1))
        await engine.tick()
        #expect(builder.sessions.first?.stopCount == 1)
    }

    @Test func aToneOutOfRangeIsBroughtInByTheEngine() async {
        let builder = FakeSessionBuilder()
        let engine = await makeEngine(builder)
        await engine.apply(.setAppTone("com.apple.Music", Tone(balance: 9)))
        #expect(await engine.currentSnapshot().apps.first?.tone.balance == 1)
    }

    @Test func aProfileKeepsTheTone() async {
        let builder = FakeSessionBuilder()
        let engine = await makeEngine(builder)
        let tone = Tone(equalizerOn: true, bands: bands([4: 5]))
        await engine.apply(.setAppTone("com.apple.Music", tone))
        await engine.apply(.saveProfile("Warm"))
        await engine.apply(.setAppTone("com.apple.Music", Tone()))
        #expect(await engine.currentSnapshot().activeProfile == nil)
        await engine.apply(.applyProfile("Warm"))
        #expect(await engine.currentSnapshot().apps.first?.tone == tone)
        #expect(await engine.currentSnapshot().activeProfile == "Warm")
    }

    @Test func aFileWithoutATonesReadsAsFlatAndABadOneIsBroughtIn() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = #"""
        {"version": 3, "apps": {"a": {"volume": 0.5}, "b": {"tone": {"equalizerOn": true, "bands": [50, 1], "balance": -3}}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.apps["a"]?.tone == Tone())
        #expect(config.apps["b"]?.tone == Tone(equalizerOn: true, bands: bands([0: 12, 1: 1]), balance: -1))
    }
}
