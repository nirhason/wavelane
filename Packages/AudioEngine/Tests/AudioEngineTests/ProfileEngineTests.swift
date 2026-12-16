@testable import AudioEngine
import Foundation
import Testing

/// Profiles: a name for what every app sounds like, to come back to.
@Suite struct ProfileEngineTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let probe = FakeProbe()
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("profile-tests-\(UUID().uuidString)", isDirectory: true)

    static let music = "com.apple.Music"
    static let safari = "com.apple.Safari"

    private func makeEngine() async -> Engine {
        let hal = FakeHAL(defaultOutput: "builtin")
        hal.simulateProcesses([
            audioProcess(10, Self.music, name: "Music", playing: true, devices: ["builtin"]),
            audioProcess(20, Self.safari, name: "Safari", playing: true, devices: ["builtin"]),
        ])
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

    private var saved: Config { ConfigStore(directory: directory).load() }

    private func row(_ engine: Engine, _ id: String) async -> AppState? {
        await engine.currentSnapshot().apps.first { $0.id == id }
    }

    @Test func aProfileKeepsWhatTheAppsSoundLike() async {
        let engine = await makeEngine()
        await engine.apply(.setAppVolume(Self.music, 0.5))
        await engine.apply(.setAppPinned(Self.safari, true))
        await engine.apply(.saveProfile("  Evening "))
        #expect(await engine.currentSnapshot().profiles == ["Evening"])
        // Only what changes the sound is part of it: a pin is not.
        #expect(saved.profiles["Evening"] == [Self.music: AppSound(volume: 0.5, muted: false, outputDeviceUID: nil)])
    }

    @Test func applyingAProfileSetsItsAppsAndPutsTheOthersBack() async {
        let engine = await makeEngine()
        await engine.apply(.setAppVolume(Self.music, 0.5))
        await engine.apply(.saveProfile("Evening"))
        await engine.apply(.setAppVolume(Self.music, 1))
        await engine.apply(.setAppMuted(Self.safari, true))
        await engine.apply(.setAppPinned(Self.safari, true))
        await engine.apply(.applyProfile("Evening"))
        #expect(await row(engine, Self.music)?.volume == 0.5)
        let safari = await row(engine, Self.safari)
        #expect(safari?.muted == false)
        // What is not sound stays as it was.
        #expect(safari?.pinned == true)
        #expect(saved.apps[Self.music]?.volume == 0.5)
        // And the sound follows: one strip for Music, none for Safari.
        let running = builder.sessions.filter { $0.stopCount == 0 }.map(\.spec)
        #expect(running.map(\.appID) == [Self.music])
        #expect(running.first?.gain == BoostMapping.gain(forVolume: 0.5))
    }

    @Test func theProfileThatMatchesIsTheActiveOne() async {
        let engine = await makeEngine()
        await engine.apply(.setAppVolume(Self.music, 0.5))
        await engine.apply(.saveProfile("Evening"))
        #expect(await engine.currentSnapshot().activeProfile == "Evening")
        await engine.apply(.setAppVolume(Self.music, 0.6))
        #expect(await engine.currentSnapshot().activeProfile == nil)
        await engine.apply(.applyProfile("Evening"))
        #expect(await engine.currentSnapshot().activeProfile == "Evening")
    }

    @Test func aProfileCanBeSavedOverAndDeleted() async {
        let engine = await makeEngine()
        await engine.apply(.saveProfile("Evening"))
        await engine.apply(.setAppMuted(Self.music, true))
        await engine.apply(.saveProfile("Evening"))
        #expect(saved.profiles["Evening"]?[Self.music]?.muted == true)
        await engine.apply(.deleteProfile("Evening"))
        #expect(await engine.currentSnapshot().profiles.isEmpty)
        #expect(saved.profiles.isEmpty)
    }

    @Test func namesAreTidiedAndAnEmptyOneIsIgnored() async {
        let engine = await makeEngine()
        await engine.apply(.saveProfile("   "))
        await engine.apply(.saveProfile(String(repeating: "x", count: 200)))
        await engine.apply(.applyProfile("no such profile"))
        let names = await engine.currentSnapshot().profiles
        #expect(names.count == 1)
        #expect(names.first?.count == Config.profileNameLimit)
    }

    @Test func thereIsALimitToHowManyAreKept() async {
        let engine = await makeEngine()
        for index in 0..<(Config.profileLimit + 5) { await engine.apply(.saveProfile("Profile \(index)")) }
        #expect(await engine.currentSnapshot().profiles.count == Config.profileLimit)
    }

    @Test func profilesSurviveTheFileAndBadValuesAreBroughtInRange() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = #"""
        {"version": 3, "profiles": {"Loud": {"a": {"volume": 99, "muted": false}, "b": {"volume": 0.5, "muted": true, "outputDevice": "dell"}},
         "": {"a": {"volume": 1, "muted": false}}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = saved
        #expect(config.profiles.keys.sorted() == ["Loud"])
        #expect(config.profiles["Loud"]?["a"]?.volume == BoostMapping.maximum)
        #expect(config.profiles["Loud"]?["b"] == AppSound(volume: 0.5, muted: true, outputDeviceUID: "dell"))
    }

    @Test func oneUnreadableSoundCostsThatEntryAndNotEveryProfile() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = #"""
        {"version": 3, "profiles": {"Good": {"a": {"volume": 0.5, "muted": false}},
         "Mixed": {"a": "nonsense", "b": {"volume": 0.4}}, "Broken": 7}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = saved
        #expect(config.profiles["Good"] == ["a": AppSound(volume: 0.5)])
        #expect(config.profiles["Mixed"] == ["b": AppSound(volume: 0.4)])
        #expect(config.profiles["Broken"] == nil)
    }

    /// Two profiles can say the same thing. The one the user chose is the
    /// one that is ticked.
    @Test func ofTwoProfilesThatMatchTheChosenOneIsActive() async {
        let engine = await makeEngine()
        await engine.apply(.setAppVolume(Self.music, 0.5))
        await engine.apply(.saveProfile("A"))
        await engine.apply(.saveProfile("B"))
        #expect(await engine.currentSnapshot().activeProfile == "B")
        await engine.apply(.applyProfile("A"))
        #expect(await engine.currentSnapshot().activeProfile == "A")
        await engine.apply(.applyProfile("B"))
        #expect(await engine.currentSnapshot().activeProfile == "B")
    }
}
