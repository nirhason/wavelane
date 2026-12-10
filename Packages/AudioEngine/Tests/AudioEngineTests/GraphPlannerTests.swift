import AudioEngine
import Testing

@Suite struct GraphPlannerTests {
    static let builtIn = DeviceInfo(
        uid: "builtin", name: "Mac mini Speakers", transport: .builtIn,
        outputChannels: 2, inputChannels: 0, sampleRate: 48_000,
        hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
    )

    static func display(sampleRate: Double = 48_000, isAlive: Bool = true, outputChannels: Int = 2) -> DeviceInfo {
        DeviceInfo(
            uid: "dell", name: "DELL U2723QE", transport: .displayPort,
            outputChannels: outputChannels, inputChannels: 0, sampleRate: sampleRate,
            hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: isAlive
        )
    }

    static func snapshot(default uid: DeviceUID?, display: DeviceInfo = display()) -> HALSnapshot {
        HALSnapshot(devices: [builtIn, display], defaultOutput: uid)
    }

    static func config(_ uid: DeviceUID, level: Float, muted: Bool = false) -> Config {
        var config = Config()
        config.softwareVolume[uid] = .init(level: level, muted: muted)
        return config
    }

    private func plan(
        _ config: Config, _ snapshot: HALSnapshot, _ permission: CapturePermission = .granted
    ) -> [SessionSpec] {
        GraphPlanner.plan(config: config, snapshot: snapshot, permission: permission)
    }

    @Test func hardwareVolumeDeviceGetsNoSession() {
        #expect(plan(Self.config("builtin", level: 0.3), Self.snapshot(default: "builtin")).isEmpty)
    }

    @Test func softwareDeviceAtFullLevelGetsNoSession() {
        #expect(plan(Self.config("dell", level: 1), Self.snapshot(default: "dell")).isEmpty)
        #expect(plan(Config(), Self.snapshot(default: "dell")).isEmpty)
    }

    @Test func softwareDeviceBelowFullGetsOneSession() throws {
        let specs = plan(Self.config("dell", level: 0.5), Self.snapshot(default: "dell"))
        let spec = try #require(specs.first)
        #expect(specs.count == 1)
        #expect(spec.kind == .deviceVolume)
        #expect(spec.deviceUID == "dell")
        #expect(spec.sampleRate == 48_000)
        #expect(spec.gain == VolumeTaper.gain(forSlider: 0.5))
    }

    @Test func mutedSoftwareDeviceGetsGainZero() throws {
        let specs = plan(Self.config("dell", level: 1, muted: true), Self.snapshot(default: "dell"))
        #expect(specs.count == 1)
        #expect(specs.first?.gain == 0)
    }

    @Test func deniedPermissionGetsNoSession() {
        #expect(plan(Self.config("dell", level: 0.5), Self.snapshot(default: "dell"), .denied).isEmpty)
    }

    @Test func permissionNotYetRequestedStillPlansTheSession() {
        // Starting the session is what makes the system ask.
        #expect(plan(Self.config("dell", level: 0.5), Self.snapshot(default: "dell"), .notRequested).count == 1)
    }

    @Test func deadOrMissingDefaultGetsNoSession() {
        let config = Self.config("dell", level: 0.5)
        #expect(plan(config, Self.snapshot(default: "dell", display: Self.display(isAlive: false))).isEmpty)
        #expect(plan(config, Self.snapshot(default: nil)).isEmpty)
        #expect(plan(config, HALSnapshot(devices: [Self.builtIn], defaultOutput: "dell")).isEmpty)
        #expect(plan(config, Self.snapshot(default: "dell", display: Self.display(outputChannels: 0))).isEmpty)
    }

    @Test func nonDefaultSoftwareDeviceGetsNoSession() {
        #expect(plan(Self.config("dell", level: 0.5), Self.snapshot(default: "builtin")).isEmpty)
    }

    @Test func sampleRateChangeChangesIdentity() throws {
        let config = Self.config("dell", level: 0.5)
        let at48 = try #require(plan(config, Self.snapshot(default: "dell")).first)
        let at44 = try #require(
            plan(config, Self.snapshot(default: "dell", display: Self.display(sampleRate: 44_100))).first
        )
        #expect(at48.identity != at44.identity)
    }

    @Test func unusableSampleRateGetsNoSession() {
        // A driver can report anything; a session needs a real rate.
        let config = Self.config("dell", level: 0.5)
        for rate in [0, -48_000, Double.nan, Double.infinity] {
            #expect(plan(config, Self.snapshot(default: "dell", display: Self.display(sampleRate: rate))).isEmpty)
        }
    }

    @Test func identityOfAnUnusableRateDoesNotTrap() {
        let spec = SessionSpec(kind: .deviceVolume, deviceUID: "dell", sampleRate: .nan, gain: 1)
        #expect(spec.identity == "deviceVolume:dell:0")
        #expect(SessionSpec(kind: .deviceVolume, deviceUID: "dell", sampleRate: 44_100, gain: 1).identity == "deviceVolume:dell:44100")
    }

    @Test func gainChangeKeepsIdentity() throws {
        let quiet = try #require(plan(Self.config("dell", level: 0.2), Self.snapshot(default: "dell")).first)
        let louder = try #require(plan(Self.config("dell", level: 0.8), Self.snapshot(default: "dell")).first)
        #expect(quiet.identity == louder.identity)
        #expect(quiet.gain != louder.gain)
    }
}
