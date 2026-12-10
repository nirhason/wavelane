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

    @Test func unknownKeysAreIgnoredAndMissingOptionalKeysDefault() throws {
        let directory = try makeDirectory()
        let json = #"{"version": 1, "somethingFromTheFuture": [1, 2, 3]}"#
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        #expect(ConfigStore(directory: directory).load() == Config())
        #expect(try backups(in: directory).isEmpty)
    }
}
