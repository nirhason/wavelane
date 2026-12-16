import Foundation

/// What an app sounds like: the part of its settings a profile keeps.
public struct AppSound: Codable, Sendable, Equatable {
    public var volume: Float
    public var muted: Bool
    public var outputDeviceUID: DeviceUID?
    public var tone: Tone
    /// The outputs the app plays on besides its own.
    public var alsoOutputs: [DeviceUID]

    public init(
        volume: Float = 1, muted: Bool = false, outputDeviceUID: DeviceUID? = nil, tone: Tone = Tone(),
        alsoOutputs: [DeviceUID] = []
    ) {
        self.alsoOutputs = alsoOutputs
        self.volume = volume
        self.muted = muted
        self.outputDeviceUID = outputDeviceUID
        self.tone = tone
    }

    private enum CodingKeys: String, CodingKey {
        case volume, muted, tone, alsoOutputs
        case outputDeviceUID = "outputDevice"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = try container.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        outputDeviceUID = try container.decodeIfPresent(DeviceUID.self, forKey: .outputDeviceUID)
        tone = (try? container.decodeIfPresent(Tone.self, forKey: .tone)) ?? Tone()
        alsoOutputs = (try? container.decodeIfPresent([DeviceUID].self, forKey: .alsoOutputs)) ?? []
    }

    /// True when this says nothing an app would not sound like anyway.
    public var isDefault: Bool { volume == 1 && !muted && outputDeviceUID == nil && tone == Tone() && alsoOutputs.isEmpty }

    /// Values a damaged file could carry, brought back in range.
    func sanitized() -> AppSound {
        AppSound(
            volume: volume.isFinite ? min(BoostMapping.maximum, max(0, volume)) : 1, muted: muted,
            outputDeviceUID: outputDeviceUID?.isEmpty == true ? nil : outputDeviceUID, tone: tone.sanitized(),
            alsoOutputs: Config.cleaned(alsoOutputs)
        )
    }
}

/// What the user has chosen for one app.
public struct AppSettings: Codable, Sendable, Equatable {
    /// 0...4, where 1 is 100% (not gain).
    public var volume: Float
    public var muted: Bool
    public var pinned: Bool
    public var hidden: Bool
    /// The user's own answer to "leave this app alone"; nil follows the
    /// default for its kind of app (`ExclusionPolicy`).
    public var excluded: Bool?
    /// The app's name when it was last seen, to show while it is not running.
    public var name: String
    /// The output the user sent this app to; nil plays wherever the app
    /// itself plays. Kept while that output is unplugged. Since version 3.
    public var outputDeviceUID: DeviceUID?
    /// The app's equaliser and balance.
    public var tone: Tone
    /// The outputs the app plays on at the same time, besides the one above.
    public var alsoOutputs: [DeviceUID]

    public init(
        volume: Float = 1, muted: Bool = false, pinned: Bool = false, hidden: Bool = false,
        excluded: Bool? = nil, name: String = "", outputDeviceUID: DeviceUID? = nil, tone: Tone = Tone(),
        alsoOutputs: [DeviceUID] = []
    ) {
        self.alsoOutputs = alsoOutputs
        self.tone = tone
        self.volume = volume
        self.muted = muted
        self.pinned = pinned
        self.hidden = hidden
        self.excluded = excluded
        self.name = name
        self.outputDeviceUID = outputDeviceUID
    }

    private enum CodingKeys: String, CodingKey {
        case volume, muted, pinned, hidden, excluded, name, tone, alsoOutputs
        case outputDeviceUID = "outputDevice"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = try container.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        muted = try container.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        excluded = try container.decodeIfPresent(Bool.self, forKey: .excluded)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        outputDeviceUID = try container.decodeIfPresent(DeviceUID.self, forKey: .outputDeviceUID)
        tone = (try? container.decodeIfPresent(Tone.self, forKey: .tone)) ?? Tone()
        alsoOutputs = (try? container.decodeIfPresent([DeviceUID].self, forKey: .alsoOutputs)) ?? []
    }

    /// The part of these settings that a profile keeps.
    public var sound: AppSound {
        get { AppSound(volume: volume, muted: muted, outputDeviceUID: outputDeviceUID, tone: tone, alsoOutputs: alsoOutputs) }
        set {
            volume = newValue.volume
            muted = newValue.muted
            outputDeviceUID = newValue.outputDeviceUID
            tone = newValue.tone
            alsoOutputs = newValue.alsoOutputs
        }
    }

    /// True when these settings say nothing an app would not have anyway.
    /// The remembered name alone is not a setting.
    public var isDefault: Bool {
        volume == 1 && !muted && !pinned && !hidden && excluded == nil && outputDeviceUID == nil && tone == Tone()
            && alsoOutputs.isEmpty
    }

    /// Whether the strip changes what the app sounds like.
    public var changesSound: Bool { muted || volume != 1 || !tone.isFlat }
}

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

    public static let current = 3

    public var version: Int
    /// Software volume per output device that has no hardware volume.
    public var softwareVolume: [DeviceUID: SoftwareVolume]
    /// Whether the keyboard volume keys drive software volume.
    public var superVolumeKeysEnabled: Bool
    /// Per-app settings by bundle identifier. Since version 2.
    public var apps: [String: AppSettings]
    /// The outputs the user prefers, most preferred first; empty leaves
    /// the choice of output to the system. Since version 3.
    public var outputPriority: [DeviceUID]
    /// Named sets of what apps sound like, by profile name and then by
    /// bundle identifier. Since version 3.
    public var profiles: [String: [String: AppSound]]
    /// The equaliser and balance of an output, by device. Only outputs
    /// whose tone says anything are kept. Read by version 3 and later; a
    /// file without it has none.
    public var outputTone: [DeviceUID: Tone]

    /// The correction for the headphones on an output, by device. Read by
    /// version 3 and later, like `outputTone`.
    public var corrections: [DeviceUID: HeadphoneCorrection]

    /// The outputs that play whatever the output in use plays, at the same
    /// time. Kept while one of them is unplugged.
    public var alsoOutputs: [DeviceUID]

    /// The virtual devices, in the order they are shown. Read by version 3
    /// and later, like `outputTone`.
    public var virtualDevices: [VirtualDevice]

    public static let profileLimit = 20
    public static let profileNameLimit = 40

    public init() {
        version = Self.current
        softwareVolume = [:]
        superVolumeKeysEnabled = true
        apps = [:]
        outputPriority = []
        profiles = [:]
        outputTone = [:]
        corrections = [:]
        alsoOutputs = []
        virtualDevices = []
    }

    private enum CodingKeys: String, CodingKey {
        case virtualDevices
        case version, softwareVolume, superVolumeKeysEnabled, apps, outputPriority, profiles, outputTone, corrections, alsoOutputs
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        // An output's volume that cannot be read costs that output its
        // volume, not the user everything else they have set.
        var volumes: [DeviceUID: SoftwareVolume] = [:]
        if let entries = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .softwareVolume) {
            for key in entries.allKeys {
                volumes[key.stringValue] = try? entries.decode(SoftwareVolume.self, forKey: key)
            }
        }
        softwareVolume = volumes
        superVolumeKeysEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .superVolumeKeysEnabled)) ?? true
        // One app's entry that cannot be read costs that entry, not the file.
        var decoded: [String: AppSettings] = [:]
        if let entries = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .apps) {
            for key in entries.allKeys {
                decoded[key.stringValue] = try? entries.decode(AppSettings.self, forKey: key)
            }
        }
        apps = decoded
        outputPriority = (try? container.decodeIfPresent([DeviceUID].self, forKey: .outputPriority)) ?? []
        // The same for profiles: a sound that cannot be read costs that
        // sound, and a profile that cannot be read costs that profile.
        var read: [String: [String: AppSound]] = [:]
        if let names = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .profiles) {
            for name in names.allKeys {
                guard let sounds = try? names.nestedContainer(keyedBy: AnyKey.self, forKey: name) else { continue }
                read[name.stringValue] = sounds.allKeys.reduce(into: [:]) { result, app in
                    result[app.stringValue] = try? sounds.decode(AppSound.self, forKey: app)
                }
            }
        }
        profiles = read
        // And for the outputs' tones: one that cannot be read costs itself.
        var tones: [DeviceUID: Tone] = [:]
        if let entries = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .outputTone) {
            for key in entries.allKeys {
                tones[key.stringValue] = try? entries.decode(Tone.self, forKey: key)
            }
        }
        outputTone = tones
        var fixes: [DeviceUID: HeadphoneCorrection] = [:]
        if let entries = try? container.nestedContainer(keyedBy: AnyKey.self, forKey: .corrections) {
            for key in entries.allKeys {
                fixes[key.stringValue] = try? entries.decode(HeadphoneCorrection.self, forKey: key)
            }
        }
        corrections = fixes
        virtualDevices = (try? container.decode(Tolerant<VirtualDevice>.self, forKey: .virtualDevices))?.items ?? []
        alsoOutputs = (try? container.decodeIfPresent([DeviceUID].self, forKey: .alsoOutputs)) ?? []
    }

    /// Values a hand-edited or damaged file could carry, brought back in range.
    /// A file of an older version comes out as the current one.
    func sanitized() -> Config {
        var copy = self
        copy.version = Self.current
        copy.apps = apps.reduce(into: [:]) { result, entry in
            var settings = entry.value
            settings.volume = settings.volume.isFinite ? min(BoostMapping.maximum, max(0, settings.volume)) : 1
            if settings.outputDeviceUID?.isEmpty == true { settings.outputDeviceUID = nil }
            settings.tone = settings.tone.sanitized()
            settings.alsoOutputs = Self.cleaned(settings.alsoOutputs)
            if !entry.key.isEmpty, !settings.isDefault { result[entry.key] = settings }
        }
        copy.outputPriority = Self.cleaned(outputPriority)
        copy.alsoOutputs = Self.cleaned(alsoOutputs)
        copy.profiles = profiles.reduce(into: [:]) { result, entry in
            guard let name = Self.profileName(entry.key) else { return }
            result[name] = entry.value.reduce(into: [:]) { sounds, app in
                let sound = app.value.sanitized()
                if !app.key.isEmpty, !sound.isDefault { sounds[app.key] = sound }
            }
        }
        copy.outputTone = outputTone.reduce(into: [:]) { result, entry in
            let tone = entry.value.sanitized()
            if !entry.key.isEmpty, tone != Tone() { result[entry.key] = tone }
        }
        copy.corrections = corrections.reduce(into: [:]) { result, entry in
            if !entry.key.isEmpty { result[entry.key] = entry.value.sanitized() }
        }
        copy.virtualDevices = VirtualDevice.sanitized(virtualDevices)
        copy.softwareVolume = softwareVolume.mapValues { entry in
            SoftwareVolume(level: entry.level.isFinite ? min(1, max(0, entry.level)) : 1, muted: entry.muted)
        }
        return copy
    }

    /// A profile's name as it is kept, or nil for one that is no name.
    static func profileName(_ raw: String) -> String? {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(profileNameLimit))
        return name.isEmpty ? nil : name
    }

    /// What every app sounds like under these settings: the content of a profile.
    var currentSounds: [String: AppSound] {
        apps.compactMapValues { $0.sound.isDefault ? nil : $0.sound }
    }

    /// A list of outputs with the blanks and the repeats taken out.
    static func cleaned(_ list: [DeviceUID]) -> [DeviceUID] {
        var seen: Set<DeviceUID> = []
        return list.filter { !$0.isEmpty && seen.insert($0).inserted }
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
            if (try? fileManager.moveItem(at: fileURL, to: target)) != nil {
                Log.engine.error("the settings could not be read; set aside as \(target.lastPathComponent), starting with none")
                return
            }
        }
        Log.engine.error("the settings could not be read, nor set aside")
    }
}
