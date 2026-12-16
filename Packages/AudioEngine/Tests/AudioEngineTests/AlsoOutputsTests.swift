@testable import AudioEngine
import Foundation
import Testing

/// Playing on several outputs at the same time.
@Suite struct AlsoOutputsTests {
    private static let musicID = "com.apple.Music"
    private static let kitchen = DeviceInfo(
        uid: "kitchen", name: "Kitchen", transport: .bluetooth, outputChannels: 2, inputChannels: 0,
        sampleRate: 44_100, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
    )
    private static let devices = [FakeHAL.builtIn, FakeHAL.dell, FakeHAL.headset, kitchen]

    private static func music(_ device: DeviceUID = "builtin") -> AudioProcess {
        audioProcess(10, musicID, name: "Music", playing: true, devices: [device])
    }

    private func wants(_ config: Config, output: DeviceUID = "builtin", processes: [AudioProcess] = [music()]) -> [SessionSpec] {
        GraphPlanner.wants(
            config: config, snapshot: HALSnapshot(devices: Self.devices, defaultOutput: output, processes: processes), ownPID: 1
        )
    }

    private func config(also: [DeviceUID] = [], _ app: AppSettings? = nil) -> Config {
        var config = Config()
        config.alsoOutputs = also
        if let app { config.apps = [Self.musicID: app] }
        return config
    }

    private func list(_ specs: [SessionSpec]) -> [String] { specs.map { "\($0.kind.rawValue) \($0.deviceUID) \($0.processes)" } }

    @Test func untouchedSoundIsRepeatedByOneMirrorForEachOutput() {
        let specs = wants(config(also: ["dell", "kitchen"]))
        #expect(list(specs) == ["mirror dell []", "mirror kitchen []"])
        #expect(specs.map(\.sourceUID) == ["builtin", "builtin"])
        #expect(specs.map(\.sampleRate) == [48_000, 44_100])
        #expect(specs.map(\.gain) == [1, 1])
    }

    /// The one in use, one that is away, and one that cannot carry a
    /// session of ours ask for nothing.
    @Test func onlyOutputsThatCanPlayAreRepeatedOn() {
        #expect(wants(config(also: ["builtin", "gone", "headset"])).isEmpty)
    }

    @Test func eachOutputKeepsItsOwnVolumeToneAndCorrection() {
        var config = config(also: ["dell"])
        let tone = Tone(balance: 0.5)
        let correction = HeadphoneCorrection(name: "a", preamp: -3, filters: [.init(kind: .peak, frequency: 100, gain: 3, q: 1)])
        config.softwareVolume = ["dell": .init(level: 0.5, muted: false)]
        config.outputTone = ["dell": tone]
        config.corrections = ["dell": correction]
        let spec = wants(config).first
        #expect(spec?.gain == VolumeTaper.gain(forSlider: 0.5))
        #expect(spec?.outputTone == tone)
        #expect(spec?.correction == correction)
    }

    /// The mirror hears the app as it was before its strip, so an app that
    /// was turned down is left out of it and repeated by a copy.
    @Test func anAppWithAStripIsRepeatedAsItSounds() {
        let specs = wants(config(also: ["kitchen"], AppSettings(volume: 0.5)))
        #expect(list(specs) == ["appCopy kitchen [10]", "app builtin [10]", "mirror kitchen [10]"])
        #expect(specs[0].gain == BoostMapping.gain(forVolume: 0.5))
        let muted = wants(config(also: ["kitchen"], AppSettings(muted: true)))
        #expect(muted.prefix(2).map(\.gain) == [0, 0])
    }

    /// Sent to an output of its own, an app is heard there and nowhere else.
    @Test func anAppSentElsewhereIsNotRepeated() {
        let specs = wants(config(also: ["kitchen"], AppSettings(outputDeviceUID: "dell")))
        #expect(list(specs) == ["app dell [10]", "mirror kitchen [10]"])
    }

    @Test func anAppLeftAloneIsNotRepeated() {
        let specs = wants(config(also: ["kitchen"], AppSettings(excluded: true)))
        #expect(list(specs) == ["mirror kitchen [10]"])
    }

    /// The app itself is not touched for it: no strip, only the copy.
    @Test func anAppCanPlayOnMoreOutputsByItself() {
        #expect(list(wants(config(AppSettings(alsoOutputs: ["dell", "builtin"])))) == ["appCopy dell [10]"])
        let sent = wants(config(AppSettings(outputDeviceUID: "dell", alsoOutputs: ["kitchen", "dell"])))
        #expect(list(sent) == ["appCopy kitchen [10]", "app dell [10]"])
    }

    /// Never twice on one output, whoever asked for it.
    @Test func theSameOutputChosenTwiceIsOneCopy() {
        let plain = wants(config(also: ["kitchen"], AppSettings(alsoOutputs: ["kitchen", "dell"])))
        #expect(list(plain) == ["appCopy dell [10]", "mirror kitchen []"])
        let strip = wants(config(also: ["kitchen"], AppSettings(volume: 0.5, alsoOutputs: ["kitchen"])))
        #expect(list(strip) == ["appCopy kitchen [10]", "app builtin [10]", "mirror kitchen [10]"])
        #expect(Set(strip.map(\.identity)).count == 3)
    }

    @Test func theOutputsOwnSessionComesLast() {
        var config = config(also: ["kitchen"], AppSettings(volume: 0.5))
        config.softwareVolume = ["dell": .init(level: 0.5, muted: false)]
        let specs = wants(config, output: "dell", processes: [Self.music("dell")])
        #expect(specs.map(\.kind) == [.appCopy, .app, .mirror, .deviceVolume])
        #expect(specs[2].sourceUID == "dell")
        // The second output is not turned down with the first.
        #expect(specs[0].gain == BoostMapping.gain(forVolume: 0.5))
    }

    @Test func theWatchdogExpectsSoundFromTheSource() {
        let mirror = SessionSpec(kind: .mirror, deviceUID: "kitchen", sampleRate: 48_000, gain: 1, processes: [10], sourceUID: "dell")
        #expect(PlaybackFacts(playing: [11: ["dell"]]).audioExpected(for: mirror))
        #expect(!PlaybackFacts(playing: [10: ["dell"]]).audioExpected(for: mirror))
        #expect(!PlaybackFacts(playing: [11: ["kitchen"]]).audioExpected(for: mirror))
    }

    @Test func ourOwnSoundIsNeverRepeated() {
        #expect(SystemSessionBuilder.tapProcesses(for: .mirror, own: 1, objects: [2, 1]) == [1, 2])
        #expect(SystemSessionBuilder.tapProcesses(for: .appCopy, own: 1, objects: [2, 1]) == [2])
    }

    // MARK: The engine

    private func start(_ builder: FakeSessionBuilder, _ folder: URL) async -> Engine {
        let hal = FakeHAL()
        hal.simulateDevices(Self.devices)
        hal.simulateProcesses([Self.music()])
        let engine = Engine(
            hal: hal, sessions: builder, store: ConfigStore(directory: folder), watchdogInterval: nil,
            permissionProbe: { _ in .granted }, ownPID: 1
        )
        await engine.start()
        return engine
    }

    @Test func choosingOutputsStartsAndStopsTheirSessions() async {
        let builder = FakeSessionBuilder()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = await start(builder, folder)
        await engine.apply(.setAlsoOutputs(["dell", "kitchen", "dell", ""]))
        await engine.waitForProbe()
        #expect(builder.sessions.map(\.spec.deviceUID) == ["dell", "kitchen"])
        #expect(await engine.currentSnapshot().alsoOutputs == ["dell", "kitchen"])
        #expect(ConfigStore(directory: folder).load().alsoOutputs == ["dell", "kitchen"])

        // Its volume is its own, and is applied live.
        await engine.apply(.setVolume(0.5, of: "dell"))
        #expect(builder.sessions[0].spec.gain == VolumeTaper.gain(forSlider: 0.5))
        #expect(await engine.currentSnapshot().output.level == 0.5)  // the built-in's own, as it was

        await engine.apply(.setAlsoOutputs(["kitchen"]))
        #expect(builder.sessions.map(\.stopCount) == [1, 0])
        #expect(engine.meters.read().isEmpty)
    }

    /// Turned down while it is repeated: the copy runs before the mirror
    /// lets go of the app.
    @Test func anAppMovesFromTheMirrorToItsCopyWithoutAGap() async {
        let builder = FakeSessionBuilder()
        let engine = await start(builder, FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await engine.apply(.setAlsoOutputs(["kitchen"]))
        await engine.waitForProbe()
        builder.events.clear()
        await engine.apply(.setAppVolume(Self.musicID, 0.5))
        let events = builder.events.all
        let copy = events.firstIndex(of: "start appCopy:\(Self.musicID)@kitchen [10]")
        let mirror = events.firstIndex(of: "processes mirror:kitchen [10]")
        #expect(events.contains("start app:\(Self.musicID) [10]"))
        #expect(copy != nil && mirror != nil)
        #expect(engine.meters.read().keys.sorted() == [Self.musicID])
        if let copy, let mirror { #expect(copy < mirror, "\(events)") }
    }

    @Test func aProfileKeepsWhereAnAppAlsoPlays() async {
        let engine = await start(FakeSessionBuilder(), FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        await engine.apply(.setAppAlsoOutputs(Self.musicID, ["dell"]))
        await engine.apply(.saveProfile("Both"))
        await engine.apply(.setAppAlsoOutputs(Self.musicID, []))
        await engine.apply(.applyProfile("Both"))
        #expect(await engine.currentSnapshot().apps.first?.alsoOutputs == ["dell"])
    }
}
