import AudioEngine
import Testing

/// A process as the tests script it.
func audioProcess(
    _ pid: Int32, _ bundleID: String, name: String? = nil, isApp: Bool = true, playing: Bool = false,
    devices: Set<DeviceUID> = [], owner: ProcessOwner? = nil
) -> AudioProcess {
    AudioProcess(
        pid: pid, bundleID: bundleID, name: name ?? bundleID, isApp: isApp, isPlaying: playing,
        outputDevices: devices, owner: owner
    )
}

@Suite struct ProcessGrouperTests {
    static let safari = ProcessOwner(pid: 100, bundleID: "com.apple.Safari", name: "Safari")

    private func groups(_ processes: [AudioProcess], ownPID: Int32 = 1) -> [AppGroup] {
        ProcessGrouper.groups(processes, ownPID: ownPID)
    }

    @Test func aHelperWithAnOwnerJoinsItsApp() throws {
        let result = groups([
            audioProcess(100, "com.apple.Safari", name: "Safari"),
            audioProcess(205, "com.apple.WebKit.GPU", name: "Safari Graphics and Media", isApp: false, owner: Self.safari),
        ])
        let group = try #require(result.first)
        #expect(result.count == 1)
        #expect(group.bundleID == "com.apple.Safari")
        #expect(group.name == "Safari")
        #expect(group.mainPID == 100)
        #expect(group.pids == [100, 205])
        #expect(group.isApp)
    }

    /// The app itself may hold no audio at all: a browser plays through its helpers.
    @Test func aHelperAloneStillStandsForItsApp() throws {
        let result = groups([
            audioProcess(205, "com.apple.WebKit.GPU", isApp: false, playing: true, owner: Self.safari),
        ])
        let group = try #require(result.first)
        #expect(group.bundleID == "com.apple.Safari")
        #expect(group.name == "Safari")
        #expect(group.mainPID == 100)
        #expect(group.pids == [205])
        #expect(group.isApp)
        #expect(group.isPlaying)
    }

    @Test func anOwnerlessHelperJoinsByBundlePrefix() throws {
        let result = groups([
            audioProcess(300, "com.google.Chrome", name: "Google Chrome"),
            audioProcess(301, "com.google.Chrome.helper", name: "Google Chrome Helper", isApp: false),
        ])
        #expect(result.count == 1)
        #expect(result.first?.bundleID == "com.google.Chrome")
        #expect(result.first?.name == "Google Chrome")
        #expect(result.first?.pids == [300, 301])
    }

    @Test func theLongestPrefixWins() {
        let result = groups([
            audioProcess(1, "com.acme.suite", name: "Suite"),
            audioProcess(2, "com.acme.suite.player", name: "Player"),
            audioProcess(3, "com.acme.suite.player.helper", isApp: false),
        ], ownPID: 99)
        #expect(result.map(\.bundleID) == ["com.acme.suite.player", "com.acme.suite"])
        #expect(result.first?.pids == [2, 3])
    }

    /// Two apps of one maker are two apps, however alike their names.
    @Test func anAppIsNeverFoldedIntoAnotherApp() {
        let result = groups([
            audioProcess(1, "com.acme.app", name: "App"),
            audioProcess(2, "com.acme.app.pro", name: "App Pro"),
        ], ownPID: 99)
        #expect(result.count == 2)
    }

    @Test func aProcessWithoutIdentityIsLeftOut() {
        #expect(groups([audioProcess(7, "", isApp: false, playing: true)]).isEmpty)
    }

    @Test func aBackgroundServiceIsAGroupButNotAnApp() throws {
        let result = groups([audioProcess(7, "com.apple.audio.daemon", isApp: false, playing: true)])
        #expect(result.count == 1)
        #expect(result.first?.isApp == false)
    }

    @Test func ourOwnProcessAndItsHelpersAreLeftOut() {
        let own = ProcessOwner(pid: 42, bundleID: "dev.example.mixer", name: "Mixer")
        let result = groups([
            audioProcess(42, "dev.example.mixer"),
            audioProcess(43, "dev.example.mixer.helper", isApp: false, owner: own),
            audioProcess(44, "dev.example.mixer.tool", isApp: false),
        ], ownPID: 42)
        #expect(result.isEmpty)
    }

    @Test func playingAndDevicesAreCombined() throws {
        let result = groups([
            audioProcess(100, "com.apple.Safari", devices: ["builtin"]),
            audioProcess(205, "com.apple.WebKit.GPU", isApp: false, playing: true, devices: ["dell"], owner: Self.safari),
        ])
        let group = try #require(result.first)
        #expect(group.isPlaying)
        #expect(group.outputDevices == ["builtin", "dell"])
    }

    @Test func groupsAreSortedByNameWhateverTheCapitals() {
        let result = groups([
            audioProcess(3, "c", name: "zed"),
            audioProcess(1, "a", name: "Music"),
            audioProcess(2, "b", name: "arc"),
        ], ownPID: 99)
        #expect(result.map(\.name) == ["arc", "Music", "zed"])
    }

    @Test func theSameProcessListedTwiceCountsOnce() {
        let result = groups([audioProcess(5, "a"), audioProcess(5, "a")], ownPID: 99)
        #expect(result.first?.pids == [5])
    }
}
