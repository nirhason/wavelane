import Foundation

/// Everything the user has chosen. Small on purpose: it is written whole.
public struct Config: Codable, Sendable, Equatable {
    public struct SoftwareVolume: Codable, Sendable, Equatable {
        /// Slider position 0...1 (not gain).
        public var level: Float
        public var muted: Bool

        public init(level: Float, muted: Bool) {
            self.level = level
            self.muted = muted
        }
    }

    public static let current = 1

    public var version: Int
    /// Software volume per output device that has no hardware volume.
    public var softwareVolume: [DeviceUID: SoftwareVolume]
    /// Whether the keyboard volume keys drive software volume.
    public var superVolumeKeysEnabled: Bool

    public init() {
        version = Self.current
        softwareVolume = [:]
        superVolumeKeysEnabled = true
    }

    private enum CodingKeys: String, CodingKey {
        case version, softwareVolume, superVolumeKeysEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        softwareVolume = try container.decodeIfPresent([DeviceUID: SoftwareVolume].self, forKey: .softwareVolume) ?? [:]
        superVolumeKeysEnabled = try container.decodeIfPresent(Bool.self, forKey: .superVolumeKeysEnabled) ?? true
    }

    /// Values a hand-edited or damaged file could carry, brought back in range.
    func sanitized() -> Config {
        var copy = self
        copy.softwareVolume = softwareVolume.mapValues { entry in
            SoftwareVolume(level: entry.level.isFinite ? min(1, max(0, entry.level)) : 1, muted: entry.muted)
        }
        return copy
    }
}

/// Reads and writes `config.json`. A file that cannot be used is set aside,
/// never deleted, and never stops the app from starting.
public final class ConfigStore: Sendable {
    private let directory: URL
    private var fileURL: URL { directory.appendingPathComponent("config.json") }

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> Config {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else { return Config() }
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(Config.self, from: data),
              (1...Config.current).contains(config.version) else {
            setAside()
            return Config()
        }
        return config.sanitized()
    }

    public func save(_ config: Config) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config.sanitized()).write(to: fileURL, options: .atomic)
    }

    private func setAside() {
        let stamp = Int(Date().timeIntervalSince1970)
        let fileManager = FileManager.default
        for suffix in ["", "-2", "-3", "-4"] {
            let target = directory.appendingPathComponent("config.invalid-\(stamp)\(suffix).json")
            if (try? fileManager.moveItem(at: fileURL, to: target)) != nil { return }
        }
    }
}
