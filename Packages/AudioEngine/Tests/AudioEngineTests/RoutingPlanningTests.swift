@testable import AudioEngine
import AudioToolbox
import CoreAudio
import Foundation
import Testing

/// What runs for the virtual devices, and how that fits with the mixer.
@Suite struct RoutingPlanningTests {
    static let music = AppPlanningTests.music
    private let id = "com.apple.Music"

    private func device(
        _ id: String = "a", channels: Int = 2, isOn: Bool = true, isOpen: Bool = false,
        sources: [RoutingSource], monitors: [RoutingMonitor] = []
    ) -> VirtualDevice {
        VirtualDevice(id: id, name: id, channels: channels, isOn: isOn, isOpen: isOpen, sources: sources, monitors: monitors)
    }

    private var app: RoutingSource {
        RoutingSource(kind: .app, reference: id, name: "Music", links: RoutingSource.firstLinks(channels: 2, into: 2))
    }
    private var mic: RoutingSource {
        RoutingSource(kind: .input, reference: "mic", name: "Mic", channels: 1, links: RoutingSource.firstLinks(channels: 1, into: 2))
    }

    private func snapshot(
        _ virtual: [VirtualDevice], processes: [AudioProcess] = [RoutingPlanningTests.music], output: DeviceUID = "builtin"
    ) -> HALSnapshot {
        HALSnapshot(
            devices: [AppPlanningTests.builtIn, AppPlanningTests.dell, AppPlanningTests.headset, FakeHAL.mic]
                + virtual.filter(\.isOn).map { PublishedDevice($0).asDevice },
            defaultOutput: output, processes: processes
        )
    }

    private func plan(
        _ virtual: [VirtualDevice], _ config: Config = Config(), processes: [AudioProcess] = [RoutingPlanningTests.music],
        output: DeviceUID = "builtin", microphone: CapturePermission = .granted
    ) -> [SessionSpec] {
        var config = config
        config.virtualDevices = virtual
        return GraphPlanner.plan(
            config: config, snapshot: snapshot(virtual, processes: processes, output: output), permission: .granted,
            microphone: microphone, ownPID: 1
        )
    }

    private func music(on uid: DeviceUID) -> AudioProcess {
        AudioProcess(
            pid: 10, bundleID: id, name: "Music", isApp: true, isPlaying: true, outputDevices: [uid], owner: nil
        )
    }

    // MARK: Feeds

    @Test func anAppIsHeardAndFeedsTheDevice() throws {
        let specs = plan([device(sources: [app])])
        let feed = try #require(specs.first)
        #expect(specs.count == 1)
        #expect(feed.kind == .feed)
        #expect(feed.deviceUID == "dev.wavelane.virtual.a")
        #expect(feed.sampleRate == 48_000)
        #expect(feed.processes == [10])
        #expect(feed.gain == 1)
        #expect(feed.routing?.routes == [0b01, 0b10])
        #expect(feed.routing?.mutes == false)
        #expect(feed.routing?.inputUID == nil)
    }

    @Test func anInputFeedsTheDevice() throws {
        let feed = try #require(plan([device(sources: [mic])], processes: []).first)
        #expect(feed.routing?.inputUID == "mic")
        #expect(feed.processes == [])
        #expect(feed.routing?.routes == [1, 1])
    }

    @Test func theSlidersAndMutesOfASourceCount() {
        var quiet = app
        quiet.volume = 0.5
        #expect(plan([device(sources: [quiet])]).map(\.gain) == [VolumeTaper.gain(forSlider: 0.5)])
        quiet.muted = true
        // It stays: un-muting must be immediate.
        #expect(plan([device(sources: [quiet])]).map(\.gain) == [0])
    }

    @Test func nothingRunsForWhatIsNotThere() {
        #expect(plan([device(isOn: false, sources: [app, mic])]).isEmpty)
        #expect(plan([device(sources: [app])], processes: []).isEmpty)
        var loose = mic
        loose.links = []
        #expect(plan([device(sources: [loose])]).isEmpty)
        var gone = mic
        gone.reference = "unplugged"
        #expect(plan([device(sources: [gone])]).isEmpty)
        // An output without inputs is no source.
        gone.reference = "dell"
        #expect(plan([device(sources: [gone])]).isEmpty)
    }

    @Test func nothingRunsUntilTheDriverHasMadeTheDevice() {
        var config = Config()
        config.virtualDevices = [device(channels: 4, sources: [mic])]
        // Not there at all, and there in its old size.
        #expect(GraphPlanner.plan(config: config, snapshot: snapshot([]), permission: .granted, ownPID: 1).isEmpty)
        #expect(GraphPlanner.plan(config: config, snapshot: snapshot([device(sources: [])]), permission: .granted, ownPID: 1).isEmpty)
    }

    /// What goes into a virtual device must not come round again.
    @Test func ourOwnDevicesAreNeitherSourceNorListener() {
        let second = device("b", sources: [
            RoutingSource(kind: .input, reference: "dev.wavelane.virtual.a", name: "a", links: [RouteLink(from: 0, to: 0)]),
        ], monitors: [RoutingMonitor(deviceUID: "dev.wavelane.virtual.a", name: "a")])
        #expect(plan([device(sources: []), second]).isEmpty)
    }

    @Test func withoutTheMicrophoneOnlyTheMixerRuns() {
        var config = Config()
        config.apps[id] = AppSettings(volume: 0.5)
        let virtual = [device(sources: [app, mic], monitors: [RoutingMonitor(deviceUID: "dell", name: "")])]
        #expect(plan(virtual, config, microphone: .denied).map(\.kind) == [.app])
        #expect(plan(virtual, config).count == 4)
    }

    @Test func oneAppFeedsTwoDevices() {
        let specs = plan([device("a", sources: [app]), device("b", sources: [app])])
        #expect(specs.map(\.kind) == [.feed, .feed])
        #expect(Set(specs.map(\.identity)).count == 2)
    }

    // MARK: What is a change and what is another session

    @Test func volumeAndConnectionsAreAppliedLiveAndASizeIsNot() throws {
        let before = try #require(plan([device(sources: [app])]).first)
        var changed = app
        changed.volume = 0.2
        changed.links = [RouteLink(from: 1, to: 0)]
        let after = try #require(plan([device(sources: [changed])]).first)
        #expect(before.identity == after.identity)
        #expect(before != after)
        let resized = try #require(plan([device(channels: 8, sources: [app])]).first)
        #expect(resized.identity != before.identity)
        #expect(resized.subject == before.subject)
    }

    // MARK: Monitors

    @Test func aDeviceIsListenedToOnAnOutput() throws {
        var config = Config()
        config.softwareVolume["dell"] = .init(level: 0.5, muted: false)
        config.outputTone["dell"] = Tone(balance: 0.5)
        let monitor = RoutingMonitor(deviceUID: "dell", name: "DELL", volume: 0.5)
        let spec = try #require(plan([device(channels: 4, sources: [], monitors: [monitor])], config, processes: []).first)
        #expect(spec.kind == .monitor)
        #expect(spec.deviceUID == "dell")
        #expect(spec.sourceUID == "dev.wavelane.virtual.a")
        #expect(spec.routing?.inputUID == "dev.wavelane.virtual.a")
        // The output's own volume and tone are nobody else's to apply.
        #expect(abs(spec.gain - VolumeTaper.gain(forSlider: 0.5) * VolumeTaper.gain(forSlider: 0.5)) < 1e-6)
        #expect(spec.outputTone.balance == 0.5)
        // Odd channels on the left, even ones on the right.
        #expect(spec.routing?.routes == [0b0101, 0b1010])
    }

    @Test func aSingleChannelIsHeardOnBothSides() {
        #expect(RoutingPlanner.foldDown(1) == [1, 1])
        #expect(RoutingPlanner.foldDown(64) == [0x5555_5555_5555_5555, 0xAAAA_AAAA_AAAA_AAAA])
    }

    // MARK: Who silences the original

    @Test func theMixersVolumeDoesNotReachTheDevice() throws {
        var config = Config()
        config.apps[id] = AppSettings(volume: 0.5, muted: true)
        let specs = plan([device(sources: [app])], config)
        #expect(specs.map(\.kind) == [.app, .feed])
        #expect(specs[1].gain == 1)
        #expect(specs[1].routing?.mutes == false)
    }

    /// Sent to the device by the mixer and a source of it as well: it would
    /// be in there twice.
    @Test func anAppThatPlaysToTheDeviceItFeedsGoesInOnce() throws {
        for (config, process) in [(sent(to: "dev.wavelane.virtual.a"), Self.music), (Config(), music(on: "dev.wavelane.virtual.a"))] {
            let specs = plan([device(sources: [app]), device("b", sources: [app])], config, processes: [process])
            #expect(specs.map(\.kind) == [.feed, .feed])
            #expect(specs.map { $0.routing?.mutes } == [true, false])
        }
    }

    @Test func anAppSentToADeviceItDoesNotFeedGetsAStripThere() throws {
        let specs = plan([device(sources: [mic])], sent(to: "dev.wavelane.virtual.a"))
        #expect(specs.map(\.kind) == [.app, .feed])
        #expect(specs[0].deviceUID == "dev.wavelane.virtual.a")
    }

    /// Silenced by its feed, the app must not be brought back by the
    /// session of the output it used to play to.
    @Test func theOutputLetsGoOfAnAppThatOnlyFeeds() throws {
        var config = sent(to: "dev.wavelane.virtual.a")
        config.softwareVolume["dell"] = .init(level: 0.5, muted: false)
        let specs = plan([device(sources: [app])], config, processes: [music(on: "dell")], output: "dell")
        let output = try #require(specs.first { $0.kind == .deviceVolume })
        #expect(output.processes == [10])
    }

    @Test func aCallAppCanBeRoutedAndStaysUntouched() throws {
        let zoom = AudioProcess(
            pid: 20, bundleID: "us.zoom.xos", name: "Zoom", isApp: true, isPlaying: true, outputDevices: ["builtin"], owner: nil
        )
        var source = app
        source.reference = "us.zoom.xos"
        let specs = plan([device(sources: [source])], processes: [zoom])
        #expect(specs.map(\.kind) == [.feed])
        #expect(specs[0].routing?.mutes == false)
    }

    @Test func arbiter() {
        let virtual = PublishedDevice(uid: "dev.wavelane.virtual.a", name: "", channels: 2, isOpen: true).asDevice
        #expect(AudibilityArbiter.muter(place: FakeHAL.dell, wantsStrip: false, feeds: [virtual.uid]) == nil)
        #expect(AudibilityArbiter.muter(place: FakeHAL.dell, wantsStrip: true, feeds: [virtual.uid]) == .strip)
        #expect(AudibilityArbiter.muter(place: virtual, wantsStrip: true, feeds: [virtual.uid]) == .feed(virtual.uid))
        #expect(AudibilityArbiter.muter(place: virtual, wantsStrip: true, feeds: ["other"]) == .strip)
        #expect(AudibilityArbiter.muter(place: nil, wantsStrip: false, feeds: []) == nil)
    }

    private func sent(to uid: DeviceUID) -> Config {
        var config = Config()
        config.apps[id] = AppSettings(outputDeviceUID: uid)
        return config
    }

    // MARK: Found by the second reader, 2026-12-16

    /// Without the microphone the feed cannot take the app over, and it
    /// must not be let through at full level.
    @Test func withoutTheMicrophoneAnAppThatWasSentAwayKeepsItsVolumes() throws {
        var config = sent(to: "dev.wavelane.virtual.a")
        config.softwareVolume["dell"] = .init(level: 0.3, muted: false)
        for microphone in [CapturePermission.notRequested, .requesting, .denied] {
            let specs = plan([device(sources: [app])], config, processes: [music(on: "dell")], output: "dell", microphone: microphone)
            #expect(specs.map(\.kind) == [.deviceVolume])
            #expect(specs.first?.processes == [])
            config.apps[id]?.muted = true
            let muted = plan([device(sources: [app])], config, processes: [music(on: "dell")], output: "dell", microphone: microphone)
            #expect(muted.first?.kind == .app)
            #expect(muted.first?.deviceUID == "dell")
            #expect(muted.first?.gain == 0)
            config.apps[id]?.muted = false
        }
    }

    @Test func nothingOpensAVirtualDeviceWithoutTheMicrophone() {
        var config = sent(to: "dev.wavelane.virtual.a")
        config.alsoOutputs = ["dev.wavelane.virtual.b"]
        let virtual = [device("a", sources: []), device("b", sources: [])]
        #expect(plan(virtual, config, microphone: .denied).allSatisfy { !$0.needsMicrophone })
        #expect(plan(virtual, config).contains { $0.needsMicrophone })
    }

    @Test func aSingleSpeakerPlaysEveryChannel() throws {
        let mono = DeviceInfo(
            uid: "mono", name: "Mono", transport: .bluetooth, outputChannels: 1, inputChannels: 0, sampleRate: 48_000,
            hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
        )
        var config = Config()
        config.virtualDevices = [device(channels: 4, sources: [], monitors: [RoutingMonitor(deviceUID: "mono", name: "", volume: 1)])]
        var system = snapshot(config.virtualDevices)
        system.devices.append(mono)
        let spec = try #require(GraphPlanner.plan(config: config, snapshot: system, permission: .granted, ownPID: 1).first)
        #expect(spec.routing?.routes == [0b1111])
        #expect(spec.gain == 0.5)
    }

    @Test func aClosedDeviceIsClosedToAnAppWithAStripToo() {
        var config = Config()
        config.apps[id] = AppSettings(volume: 0.5)
        let processes = [music(on: "dev.wavelane.virtual.a")]
        #expect(plan([device(sources: [])], config, processes: processes).isEmpty)
        #expect(plan([device(isOpen: true, sources: [])], config, processes: processes).map(\.kind) == [.app])
    }

    @Test func aDeviceThatAlsoPlaysAnAppItIsFedGetsItOnce() throws {
        let virtual = [device(sources: [app])]
        var config = Config()
        config.alsoOutputs = ["dev.wavelane.virtual.a"]
        let mirrored = plan(virtual, config)
        #expect(mirrored.map(\.kind) == [.feed, .mirror])
        #expect(mirrored.last?.processes == [10])
        config.apps[id] = AppSettings(volume: 0.5)
        #expect(!plan(virtual, config).contains { $0.kind == .appCopy })
        config.alsoOutputs = []
        config.apps[id] = AppSettings(alsoOutputs: ["dev.wavelane.virtual.a", "dell"])
        #expect(plan(virtual, config).filter { $0.kind == .appCopy }.map(\.deviceUID) == ["dell"])
    }

    @Test func anothersLoopbackIsNotSourceAndListenerAtOnce() {
        let loopback = DeviceInfo(
            uid: "loop", name: "Loop", transport: .virtual, outputChannels: 2, inputChannels: 2, sampleRate: 48_000,
            hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
        )
        func input(_ uid: DeviceUID) -> RoutingSource {
            RoutingSource(kind: .input, reference: uid, name: "", links: RoutingSource.firstLinks(channels: 2, into: 2))
        }
        var config = Config()
        config.virtualDevices = [
            device("a", sources: [input("loop")], monitors: [RoutingMonitor(deviceUID: "loop", name: "")]),
            device("b", sources: [input("headset")], monitors: [RoutingMonitor(deviceUID: "headset", name: "")]),
        ]
        var system = snapshot(config.virtualDevices)
        system.devices.append(loopback)
        let specs = GraphPlanner.plan(config: config, snapshot: system, permission: .granted, ownPID: 1)
        #expect(specs.map(\.kind) == [.feed, .feed, .monitor])
    }

    // MARK: The streams of a session's private device

    @Test func streamsOfOthersAreNeverTakenForOurs() {
        // A tap on an output without inputs, as always.
        #expect(StreamLayout(ofOutput: [], ofInput: [], tap: 2).own == 0..<1)
        // A tap into a virtual device, whose own input comes first.
        let feed = StreamLayout(ofOutput: [4], ofInput: [], tap: 2)
        #expect(feed.own == 1..<2)
        #expect(feed.accepts([4, 2]))
        #expect(!feed.accepts([2, 4]))
        #expect(!feed.accepts([2]))
        // A microphone with two streams into it.
        let input = StreamLayout(ofOutput: [2], ofInput: [1, 1], tap: nil)
        #expect(input.own == 1..<3)
        #expect(input.accepts([2, 1, 1]))
        #expect(!input.accepts([2, 1]))
        // Nothing to read at all.
        #expect(!StreamLayout(ofOutput: [2], ofInput: [], tap: nil).accepts([2]))
        // Before the system lists the tap's stream.
        #expect(StreamLayout(ofOutput: [], ofInput: [], tap: 2).accepts([]))
    }

    @Test func anInputJoinsTheOutputsClock() throws {
        let description = TapIO.aggregateDescription(
            uid: "sc.x", name: "x", outputDeviceUID: "virtual", inputDeviceUID: "mic", tapUUID: nil
        )
        #expect(description["master"] as? String == "virtual")
        #expect(description["clock"] as? String == "virtual")
        #expect(description["taps"] == nil)
        #expect(description["tapautostart"] == nil)
        let members = try #require(description["subdevices"] as? [[String: Any]])
        #expect(members.map { $0["uid"] as? String } == ["virtual", "mic"])
        #expect(members[0]["drift"] == nil)
        #expect(members[1]["drift"] as? Bool == true)
    }

    // MARK: Health

    @Test func silenceIsNoFaultOfAnInputAndAStallIs() {
        let playing = PlaybackFacts(playing: [10: ["builtin"]])
        let specs = plan([device(sources: [app, mic], monitors: [RoutingMonitor(deviceUID: "dell", name: "")])])
        #expect(specs.map(playing.audioExpected) == [true, false, false])
        #expect(specs.map(playing.turningExpected) == [true, true, true])
        let quiet = PlaybackFacts(playing: [:])
        #expect(specs.map(quiet.turningExpected) == [false, true, true])
    }
}
