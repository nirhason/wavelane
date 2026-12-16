@testable import AudioEngine
import Foundation
import Testing

/// An app that the user has sent to an output of their choosing.
@Suite struct RedirectPlanningTests {
    static let music = AppPlanningTests.music

    private func snapshot(_ processes: [AudioProcess], default uid: DeviceUID = "builtin") -> HALSnapshot {
        HALSnapshot(
            devices: [AppPlanningTests.builtIn, AppPlanningTests.dell, AppPlanningTests.headset],
            defaultOutput: uid, processes: processes
        )
    }

    private func config(_ settings: AppSettings, dell: Config.SoftwareVolume? = nil) -> Config {
        var config = Config()
        config.apps = ["com.apple.Music": settings]
        if let dell { config.softwareVolume["dell"] = dell }
        return config
    }

    private func plan(_ config: Config, _ snapshot: HALSnapshot) -> [SessionSpec] {
        GraphPlanner.plan(config: config, snapshot: snapshot, permission: .granted, ownPID: 1)
    }

    @Test func aRedirectedAppGetsAStripOnTheChosenOutput() throws {
        let specs = plan(config(AppSettings(outputDeviceUID: "dell")), snapshot([Self.music]))
        let spec = try #require(specs.first)
        #expect(specs.count == 1)
        #expect(spec.kind == .app)
        #expect(spec.deviceUID == "dell")
        #expect(spec.sampleRate == 48_000)
        #expect(spec.processes == [10])
        // At 100% the strip only moves the sound.
        #expect(spec.gain == 1)
    }

    @Test func aRedirectedAppKeepsItsOwnVolume() {
        let specs = plan(config(AppSettings(volume: 0.5, outputDeviceUID: "dell")), snapshot([Self.music]))
        #expect(specs.map(\.gain) == [VolumeTaper.gain(forSlider: 0.5)])
        #expect(specs.map(\.deviceUID) == ["dell"])
    }

    /// The chosen output is turned down in software, and nothing else would
    /// turn the app down there: it is not the default, so it has no session
    /// of its own.
    @Test func aRedirectedAppIsTurnedDownWithTheOutputItWasSentTo() {
        let specs = plan(
            config(AppSettings(outputDeviceUID: "dell"), dell: .init(level: 0.5, muted: false)), snapshot([Self.music])
        )
        #expect(specs.map(\.gain) == [VolumeTaper.gain(forSlider: 0.5)])
    }

    /// A mute is of the moment, and the only place to undo it is the Output
    /// row, which shows the output in use. Left behind on an output that is
    /// no longer in use, it would silence an app sent there with no way to
    /// see why. The level is kept: it is what stops a monitor with no volume
    /// of its own from playing at full.
    @Test func aMuteLeftOnAnOutputNoLongerInUseDoesNotSilenceAnAppSentThere() {
        let specs = plan(
            config(AppSettings(outputDeviceUID: "dell"), dell: .init(level: 0.5, muted: true)), snapshot([Self.music])
        )
        #expect(specs.map(\.gain) == [VolumeTaper.gain(forSlider: 0.5)])
    }

    /// Sent to the output in use, the app is as muted as everything else there.
    @Test func anAppSentToTheMutedOutputInUseIsSilent() {
        // Music plays to the speakers; the monitor is the output in use.
        let specs = plan(
            config(AppSettings(outputDeviceUID: "dell"), dell: .init(level: 0.5, muted: true)),
            snapshot([Self.music], default: "dell")
        )
        let strip = specs.first { $0.appID == "com.apple.Music" }
        #expect(strip?.gain == 0)
    }

    @Test func anOutputThatIsNotThereLeavesTheAppWhereItPlays() {
        #expect(plan(config(AppSettings(outputDeviceUID: "unplugged")), snapshot([Self.music])).isEmpty)
        let quieter = plan(config(AppSettings(volume: 0.5, outputDeviceUID: "unplugged")), snapshot([Self.music]))
        #expect(quieter.map(\.deviceUID) == ["builtin"])
    }

    @Test func sendingAnAppWhereItAlreadyPlaysChangesNothing() {
        #expect(plan(config(AppSettings(outputDeviceUID: "builtin")), snapshot([Self.music])).isEmpty)
    }

    /// The app is muted where it plays, so that output's own session must
    /// not carry it as well.
    @Test func anAppSentAwayFromAnOutputWithSoftwareVolumeLeavesItsTap() throws {
        let onDell = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])
        let specs = plan(
            config(AppSettings(outputDeviceUID: "builtin"), dell: .init(level: 0.5, muted: false)),
            snapshot([onDell], default: "dell")
        )
        #expect(specs.map(\.kind) == [.app, .deviceVolume])
        let strip = try #require(specs.first)
        #expect(strip.deviceUID == "builtin")
        // The built-in output has a volume of its own: the strip adds none.
        #expect(strip.gain == 1)
        #expect(specs.last?.processes == [10])
    }

    @Test func anAppIsNotSentToAnOutputThatCannotCarryAStrip() {
        #expect(plan(config(AppSettings(outputDeviceUID: "headset")), snapshot([Self.music])).isEmpty)
    }

    /// The strip runs on the chosen output; the one the app plays to is only
    /// tapped, and its inputs do not come into it.
    @Test func anAppOnAnOutputWithInputsCanBeSentElsewhere() {
        let onHeadset = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["headset"])
        let specs = plan(config(AppSettings(outputDeviceUID: "builtin")), snapshot([onHeadset], default: "headset"))
        #expect(specs.map(\.deviceUID) == ["builtin"])
    }

    @Test func anAppThatIsLeftAloneIsNotSentAnywhere() {
        let specs = plan(
            config(AppSettings(excluded: true, outputDeviceUID: "dell")), snapshot([Self.music])
        )
        #expect(specs.isEmpty)
    }

    @Test func theChosenOutputIsASettingWorthKeeping() throws {
        #expect(!AppSettings(outputDeviceUID: "dell").isDefault)
        var config = Config()
        config.apps["com.apple.Music"] = AppSettings(outputDeviceUID: "dell")
        config.apps["com.apple.Safari"] = AppSettings(outputDeviceUID: "")
        let data = try JSONEncoder().encode(config)
        let read = try JSONDecoder().decode(Config.self, from: data).sanitized()
        #expect(read.apps["com.apple.Music"]?.outputDeviceUID == "dell")
        // An empty name is no choice at all.
        #expect(read.apps["com.apple.Safari"] == nil)
    }
}
