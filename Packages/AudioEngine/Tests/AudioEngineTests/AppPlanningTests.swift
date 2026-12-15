@testable import AudioEngine
import Testing

/// Which apps get a session of their own, and what the output's own session
/// then has to leave out.
@Suite struct AppPlanningTests {
    static let builtIn = GraphPlannerTests.builtIn
    static let dell = GraphPlannerTests.display()
    static let headset = DeviceInfo(
        uid: "headset", name: "Headset", transport: .usb, outputChannels: 2, inputChannels: 1,
        sampleRate: 44_100, hasHardwareOutputVolume: true, hasHardwareInputVolume: true, isAlive: true
    )
    static let safari = ProcessOwner(pid: 100, bundleID: "com.apple.Safari", name: "Safari")

    static let music = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["builtin"])
    static let safariHelper = audioProcess(
        205, "com.apple.WebKit.GPU", isApp: false, playing: true, devices: ["builtin"], owner: safari
    )
    static let zoom = audioProcess(30, "us.zoom.xos", name: "zoom.us", playing: true, devices: ["builtin"])

    private func snapshot(
        _ processes: [AudioProcess], default uid: DeviceUID = "builtin"
    ) -> HALSnapshot {
        HALSnapshot(devices: [Self.builtIn, Self.dell, Self.headset], defaultOutput: uid, processes: processes)
    }

    private func config(_ apps: [String: AppSettings], dell: Config.SoftwareVolume? = nil) -> Config {
        var config = Config()
        config.apps = apps
        if let dell { config.softwareVolume["dell"] = dell }
        return config
    }

    private func plan(
        _ config: Config, _ snapshot: HALSnapshot, panelOpen: Bool = false,
        permission: CapturePermission = .granted
    ) -> [SessionSpec] {
        GraphPlanner.plan(config: config, snapshot: snapshot, permission: permission, panelOpen: panelOpen, ownPID: 1)
    }

    @Test func anUntouchedAppGetsNoSession() {
        #expect(plan(config([:]), snapshot([Self.music, Self.safariHelper])).isEmpty)
        // Pinning or hiding a row changes nothing about the sound.
        #expect(plan(config(["com.apple.Music": AppSettings(pinned: true)]), snapshot([Self.music])).isEmpty)
    }

    @Test func aQuieterAppGetsAStripOnItsDevice() throws {
        let specs = plan(config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([Self.music, Self.safariHelper]))
        let spec = try #require(specs.first)
        #expect(specs.count == 1)
        #expect(spec.kind == .app)
        #expect(spec.appID == "com.apple.Music")
        #expect(spec.deviceUID == "builtin")
        #expect(spec.sampleRate == 48_000)
        #expect(spec.processes == [10])
        #expect(spec.gain == VolumeTaper.gain(forSlider: 0.5))
    }

    /// A strip is ready before the app makes a sound, so that its first note
    /// is not heard at full level.
    @Test func aStripDoesNotWaitForTheAppToPlay() {
        let idle = audioProcess(10, "com.apple.Music", name: "Music")
        #expect(plan(config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([idle])).count == 1)
    }

    @Test func aStripTakesEveryHelperOfItsApp() throws {
        let app = audioProcess(100, "com.apple.Safari", name: "Safari")
        let specs = plan(config(["com.apple.Safari": AppSettings(volume: 0.5)]), snapshot([Self.safariHelper, app]))
        #expect(specs.first?.processes == [100, 205])
    }

    @Test func aMutedAppGetsGainZero() {
        let specs = plan(config(["com.apple.Music": AppSettings(volume: 1, muted: true)]), snapshot([Self.music]))
        #expect(specs.map(\.gain) == [0])
    }

    @Test func aBoostedAppGetsGainAboveOne() {
        let specs = plan(config(["com.apple.Music": AppSettings(volume: 4)]), snapshot([Self.music]))
        #expect(specs.map(\.gain) == [BoostMapping.gain(forVolume: 4)])
    }

    @Test func anAppThatPlaysElsewhereIsStrippedThere() {
        let onDell = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])
        let specs = plan(config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([onDell]))
        #expect(specs.map(\.deviceUID) == ["dell"])
    }

    @Test func anAppWithNoDeviceOrSeveralGoesToTheDefaultOutput() {
        let nowhere = audioProcess(10, "com.apple.Music", name: "Music")
        let both = audioProcess(11, "com.spotify.client", name: "Spotify", devices: ["builtin", "dell"])
        let specs = plan(
            config(["com.apple.Music": AppSettings(volume: 0.5), "com.spotify.client": AppSettings(volume: 0.5)]),
            snapshot([nowhere, both], default: "dell")
        )
        #expect(specs.map(\.deviceUID) == ["dell", "dell"])
    }

    /// On an output with software volume a stripped app is heard once: it
    /// leaves the output's own tap and takes the output's gain with it.
    @Test func aStrippedAppLeavesTheDeviceTapAndCarriesTheDeviceGain() throws {
        let music = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])
        let other = audioProcess(20, "com.spotify.client", name: "Spotify", playing: true, devices: ["dell"])
        let specs = plan(
            config(["com.apple.Music": AppSettings(volume: 0.5)], dell: .init(level: 0.25, muted: false)),
            snapshot([music, other], default: "dell")
        )
        #expect(specs.map(\.kind) == [.app, .deviceVolume])
        let app = try #require(specs.first)
        let device = try #require(specs.last)
        #expect(app.gain == VolumeTaper.gain(forSlider: 0.5) * VolumeTaper.gain(forSlider: 0.25))
        #expect(device.gain == VolumeTaper.gain(forSlider: 0.25))
        #expect(device.processes == [10])
        #expect(device.identity == "deviceVolume:dell:48000")
    }

    @Test func aMutedOutputMutesItsStrippedApps() {
        let music = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])
        let specs = plan(
            config(["com.apple.Music": AppSettings(volume: 2)], dell: .init(level: 1, muted: true)),
            snapshot([music], default: "dell")
        )
        #expect(specs.map(\.gain) == [0, 0])
    }

    @Test func anExcludedAppIsNeverTapped() {
        // A call app is left alone whatever volume it was once given.
        let specs = plan(
            config(["us.zoom.xos": AppSettings(volume: 0.3, muted: true)]), snapshot([Self.zoom]), panelOpen: true
        )
        #expect(specs.isEmpty)
        // And so is any app the user said to leave alone.
        let own = plan(
            config(["com.apple.Music": AppSettings(volume: 0.3, excluded: true)]), snapshot([Self.music]), panelOpen: true
        )
        #expect(own.isEmpty)
    }

    @Test func aUserCanStripACallAppByRemovingTheExclusion() {
        let specs = plan(config(["us.zoom.xos": AppSettings(volume: 0.5, excluded: false)]), snapshot([Self.zoom]))
        #expect(specs.map(\.appID) == ["us.zoom.xos"])
    }

    /// An excluded app still follows the output's software volume: it stays
    /// in the output's tap.
    @Test func anExcludedAppStaysInTheDeviceTap() {
        let zoom = audioProcess(30, "us.zoom.xos", name: "zoom.us", playing: true, devices: ["dell"])
        let specs = plan(config([:], dell: .init(level: 0.5, muted: false)), snapshot([zoom], default: "dell"))
        #expect(specs.map(\.kind) == [.deviceVolume])
        #expect(specs.first?.processes == [])
    }

    /// Until it is measured where the tap sits among such a device's inputs.
    @Test func anAppOnADeviceWithInputsIsSkippedForNow() {
        let onHeadset = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["headset"])
        #expect(plan(config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([onHeadset]), panelOpen: true).isEmpty)
        #expect(!Self.headset.supportsAppSessions)
        #expect(Self.builtIn.supportsAppSessions)
    }

    @Test func metersOnlyWhileThePanelIsOpen() throws {
        let processes = [Self.music, Self.safariHelper]
        #expect(plan(config([:]), snapshot(processes)).isEmpty)
        let specs = plan(config([:]), snapshot(processes), panelOpen: true)
        #expect(specs.map(\.kind) == [.meter, .meter])
        #expect(specs.map(\.appID) == ["com.apple.Music", "com.apple.Safari"])
        #expect(specs.map(\.gain) == [0, 0])
        #expect(specs.last?.processes == [205])
        #expect(specs.first?.identity == "meter:com.apple.Music@builtin:48000")
    }

    @Test func aSilentAppGetsNoMeter() {
        let idle = audioProcess(10, "com.apple.Music", name: "Music")
        #expect(plan(config([:]), snapshot([idle]), panelOpen: true).isEmpty)
    }

    @Test func aBackgroundServiceGetsNoMeter() {
        let service = audioProcess(7, "com.apple.audio.daemon", isApp: false, playing: true, devices: ["builtin"])
        #expect(plan(config([:]), snapshot([service]), panelOpen: true).isEmpty)
    }

    /// Its strip already measures it.
    @Test func aStrippedAppNeedsNoMeterSession() {
        let specs = plan(
            config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([Self.music, Self.safariHelper]),
            panelOpen: true
        )
        #expect(specs.map(\.kind) == [.app, .meter])
        #expect(specs.map(\.appID) == ["com.apple.Music", "com.apple.Safari"])
    }

    @Test func noMoreThanTwelveMeters() {
        let many = (0..<20).map {
            audioProcess(Int32(100 + $0), "app.number\($0)", name: String(format: "App %02d", $0), playing: true, devices: ["builtin"])
        }
        let specs = plan(config([:]), snapshot(many), panelOpen: true)
        #expect(specs.count == GraphPlanner.meterLimit)
        #expect(GraphPlanner.meterLimit == 12)
        #expect(specs.first?.appID == "app.number0")
    }

    @Test func ourOwnProcessIsNeverPlanned() {
        let own = audioProcess(1, "dev.example.mixer", name: "Mixer", playing: true, devices: ["builtin"])
        #expect(plan(config(["dev.example.mixer": AppSettings(volume: 0.5)]), snapshot([own]), panelOpen: true).isEmpty)
    }

    @Test func withoutPermissionNothingIsPlanned() {
        for permission in [CapturePermission.notRequested, .requesting, .denied] {
            let specs = plan(
                config(["com.apple.Music": AppSettings(volume: 0.5)]), snapshot([Self.music, Self.safariHelper]),
                panelOpen: true, permission: permission
            )
            #expect(specs.isEmpty)
        }
    }

    // MARK: Specs

    @Test func identitiesOfTheThreeKindsDiffer() {
        let app = SessionSpec(kind: .app, deviceUID: "dell", sampleRate: 48_000, gain: 1, appID: "com.apple.Music", processes: [1])
        let meter = SessionSpec(kind: .meter, deviceUID: "dell", sampleRate: 48_000, gain: 0, appID: "com.apple.Music", processes: [1])
        let device = SessionSpec(kind: .deviceVolume, deviceUID: "dell", sampleRate: 48_000, gain: 1)
        #expect(app.identity == "app:com.apple.Music@dell:48000")
        #expect(Set([app.identity, meter.identity, device.identity]).count == 3)
    }

    /// A helper coming or going is applied to the running session, so it
    /// must not look like a different session.
    @Test func anAppIdentityDoesNotChangeWithItsProcesses() {
        var spec = SessionSpec(kind: .app, deviceUID: "dell", sampleRate: 48_000, gain: 1, appID: "a", processes: [1])
        let before = spec.identity
        spec.processes = [1, 2, 3]
        #expect(spec.identity == before)
        #expect(spec.subject == "app:a")
        #expect(SessionSpec(kind: .deviceVolume, deviceUID: "dell", sampleRate: 44_100, gain: 1).subject == "deviceVolume:dell")
    }
}
