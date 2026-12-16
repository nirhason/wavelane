import AudioEngine
import Foundation
import Testing

@Suite struct ConfigStoreTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("config-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func backups(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("config.invalid-") && $0.hasSuffix(".json") }
    }

    private func sample() -> Config {
        var config = Config()
        config.softwareVolume["DELL-1"] = .init(level: 0.4, muted: true)
        config.superVolumeKeysEnabled = false
        return config
    }

    @Test func missingFileGivesDefaults() throws {
        let directory = try makeDirectory()
        let config = ConfigStore(directory: directory).load()
        #expect(config == Config())
        #expect(config.version == Config.current)
        #expect(config.superVolumeKeysEnabled)
        #expect(config.softwareVolume.isEmpty)
    }

    @Test func saveThenLoadRoundTrips() throws {
        let store = ConfigStore(directory: try makeDirectory())
        try store.save(sample())
        #expect(store.load() == sample())
    }

    @Test func saveCreatesTheDirectory() throws {
        let directory = try makeDirectory().appendingPathComponent("nested/deeper", isDirectory: true)
        let store = ConfigStore(directory: directory)
        try store.save(sample())
        #expect(store.load() == sample())
    }

    @Test func corruptFileGivesDefaultsAndIsKeptAsBackup() throws {
        let directory = try makeDirectory()
        try Data("{not json".utf8).write(to: directory.appendingPathComponent("config.json"))
        #expect(ConfigStore(directory: directory).load() == Config())
        #expect(try backups(in: directory).count == 1)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path))
    }

    @Test func truncatedFileGivesDefaults() throws {
        let directory = try makeDirectory()
        let store = ConfigStore(directory: directory)
        try store.save(sample())
        let file = directory.appendingPathComponent("config.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        #expect(store.load() == Config())
    }

    @Test func newerVersionGivesDefaultsAndIsKeptAsBackup() throws {
        let directory = try makeDirectory()
        let json = #"{"version": 99, "softwareVolume": {}, "superVolumeKeysEnabled": false}"#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        #expect(ConfigStore(directory: directory).load() == Config())
        #expect(try backups(in: directory).count == 1)
    }

    @Test func outOfRangeLevelIsClamped() throws {
        let directory = try makeDirectory()
        let json = #"""
        {"version": 1, "superVolumeKeysEnabled": true,
         "softwareVolume": {"loud": {"level": 7, "muted": false}, "negative": {"level": -3, "muted": true}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.softwareVolume["loud"] == .init(level: 1, muted: false))
        #expect(config.softwareVolume["negative"] == .init(level: 0, muted: true))
    }

    /// It used to cost the user every setting they had.
    @Test func oneOutputsVolumeThatCannotBeReadCostsOnlyItself() throws {
        let directory = try makeDirectory()
        let json = #"""
        {"version": 3, "superVolumeKeysEnabled": "yes",
         "softwareVolume": {"good": {"level": 0.4, "muted": false}, "bad": {"level": "loud"}},
         "apps": {"music": {"volume": 0.5}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.softwareVolume == ["good": .init(level: 0.4, muted: false)])
        #expect(config.superVolumeKeysEnabled)
        #expect(config.apps["music"]?.volume == 0.5)
        #expect(try backups(in: directory).isEmpty)
    }

    @Test func unknownKeysAreIgnoredAndMissingOptionalKeysDefault() throws {
        let directory = try makeDirectory()
        let json = #"{"version": 1, "somethingFromTheFuture": [1, 2, 3]}"#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        #expect(ConfigStore(directory: directory).load() == Config())
        #expect(try backups(in: directory).isEmpty)
    }

    // MARK: Per-app settings (version 2)

    @Test func aVersionOneFileLoadsWithNoAppsAndBecomesCurrent() throws {
        let directory = try makeDirectory()
        let json = #"""
        {"version": 1, "superVolumeKeysEnabled": false,
         "softwareVolume": {"DELL-1": {"level": 0.4, "muted": true}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.apps.isEmpty)
        #expect(config.version == 3)
        #expect(Config.current == 3)
        #expect(config.softwareVolume["DELL-1"] == .init(level: 0.4, muted: true))
        #expect(!config.superVolumeKeysEnabled)
        #expect(try backups(in: directory).isEmpty)
    }

    @Test func appSettingsRoundTrip() throws {
        let store = ConfigStore(directory: try makeDirectory())
        var config = sample()
        config.apps["com.apple.Music"] = AppSettings(volume: 2.5, muted: true, pinned: true, hidden: false, excluded: nil)
        config.apps["us.zoom.xos"] = AppSettings(excluded: false)
        try store.save(config)
        #expect(store.load() == config)
    }

    @Test func anAppVolumeOutOfRangeIsBroughtBack() throws {
        let directory = try makeDirectory()
        let json = #"""
        {"version": 2, "apps": {"loud": {"volume": 9}, "negative": {"volume": -1, "muted": true},
                                "partial": {"pinned": true}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.apps["loud"]?.volume == 4)
        #expect(config.apps["negative"] == AppSettings(volume: 0, muted: true))
        #expect(config.apps["partial"] == AppSettings(pinned: true))
    }

    @Test func settingsThatSayNothingAreNotKept() throws {
        let store = ConfigStore(directory: try makeDirectory())
        var config = Config()
        config.apps["com.apple.Music"] = AppSettings()
        config.apps[""] = AppSettings(volume: 0.5)
        try store.save(config)
        #expect(store.load().apps.isEmpty)
    }

    @Test func aDamagedAppEntryDoesNotCostTheRest() throws {
        let directory = try makeDirectory()
        let json = #"""
        {"version": 2, "softwareVolume": {"DELL-1": {"level": 0.4, "muted": false}},
         "apps": {"broken": {"volume": "loud"}, "fine": {"volume": 0.5}}}
        """#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let config = ConfigStore(directory: directory).load()
        #expect(config.softwareVolume["DELL-1"] == .init(level: 0.4, muted: false))
        #expect(config.apps["fine"] == AppSettings(volume: 0.5))
        #expect(config.apps["broken"] == nil)
        #expect(try backups(in: directory).isEmpty)
    }
}
