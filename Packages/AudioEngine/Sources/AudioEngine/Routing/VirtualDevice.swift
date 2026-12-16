import Foundation

/// One connection: a channel of a source into a channel of the device.
/// Channels count from 0.
public struct RouteLink: Codable, Hashable, Sendable {
    public let from: Int
    public let to: Int

    public init(from: Int, to: Int) {
        self.from = from
        self.to = to
    }
}

/// An app or an input that feeds a virtual device.
public struct RoutingSource: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case app, input }

    public var kind: Kind
    /// The app's bundle identifier, or the input's device UID.
    public var reference: String
    /// The name when it was last seen, to show while it is not there.
    public var name: String
    /// How many channels it has. An app always has two.
    public var channels: Int
    /// Slider position 0...1 (not gain).
    public var volume: Float
    public var muted: Bool
    public var links: Set<RouteLink>

    /// A device takes each app and each input once.
    public var id: String { "\(kind.rawValue):\(reference)" }

    public init(
        kind: Kind, reference: String, name: String, channels: Int = 2, volume: Float = 1, muted: Bool = false,
        links: Set<RouteLink>
    ) {
        self.kind = kind
        self.reference = reference
        self.name = name
        self.channels = channels
        self.volume = volume
        self.muted = muted
        self.links = links
    }

    /// The connections a source starts with: its first two channels to the
    /// first two of the device, or its only one to both.
    public static func firstLinks(channels: Int, into device: Int) -> Set<RouteLink> {
        guard device > 1 else { return Set((0..<min(2, max(1, channels))).map { RouteLink(from: $0, to: 0) }) }
        return channels < 2
            ? [RouteLink(from: 0, to: 0), RouteLink(from: 0, to: 1)]
            : [RouteLink(from: 0, to: 0), RouteLink(from: 1, to: 1)]
    }
}

/// An output the device is listened to on.
public struct RoutingMonitor: Codable, Sendable, Equatable, Identifiable {
    public var deviceUID: DeviceUID
    public var name: String
    /// Slider position 0...1 (not gain).
    public var volume: Float
    public var muted: Bool

    public var id: DeviceUID { deviceUID }

    public init(deviceUID: DeviceUID, name: String, volume: Float = 0.8, muted: Bool = false) {
        self.deviceUID = deviceUID
        self.name = name
        self.volume = volume
        self.muted = muted
    }
}

/// An audio device that exists only in software: other apps see it as a
/// microphone and as a speaker, and it carries whatever is routed into it.
public struct VirtualDevice: Codable, Sendable, Equatable, Identifiable {
    public static let uidPrefix = "dev.wavelane.virtual."
    public static let limit = 16
    public static let channelLimit = 64
    public static let nameLimit = 64
    /// The same in the driver's count, where one emoji can be eleven.
    static let nameLimitUTF16 = 128
    /// What the driver runs every one of them at.
    public static let sampleRate = 48_000.0

    /// Never changes, so that apps that were set to the device find it
    /// again whatever it is called.
    public let id: String
    public var name: String
    public var channels: Int
    /// Off, the device is not there for anybody; everything is remembered.
    public var isOn: Bool
    /// Whether other apps may play into it.
    public var isOpen: Bool
    public var sources: [RoutingSource]
    public var monitors: [RoutingMonitor]

    public var uid: DeviceUID { Self.uidPrefix + id }

    public init(
        id: String = UUID().uuidString, name: String, channels: Int = 2, isOn: Bool = true, isOpen: Bool = false,
        sources: [RoutingSource] = [], monitors: [RoutingMonitor] = []
    ) {
        self.id = id
        self.name = name
        self.channels = channels
        self.isOn = isOn
        self.isOpen = isOpen
        self.sources = sources
        self.monitors = monitors
    }

    private enum CodingKeys: String, CodingKey { case id, name, channels, isOn, isOpen, sources, monitors }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        channels = (try? container.decode(Int.self, forKey: .channels)) ?? 2
        isOn = (try? container.decode(Bool.self, forKey: .isOn)) ?? true
        isOpen = (try? container.decode(Bool.self, forKey: .isOpen)) ?? false
        sources = (try? container.decode(Tolerant<RoutingSource>.self, forKey: .sources))?.items ?? []
        monitors = (try? container.decode(Tolerant<RoutingMonitor>.self, forKey: .monitors))?.items ?? []
    }

    /// Whatever it is given, a device that can exist; nil for one without
    /// an identity. Connections to channels it no longer has are let go.
    public func sanitized() -> VirtualDevice? {
        guard !id.isEmpty, id.utf8.count <= 64 else { return nil }
        var copy = self
        var trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
        while trimmed.utf16.count > Self.nameLimitUTF16 { trimmed.removeLast() }
        copy.name = trimmed.isEmpty ? "Virtual Device" : trimmed
        copy.channels = min(Self.channelLimit, max(1, channels))
        var seen: Set<String> = []
        copy.sources = sources.compactMap { source in
            guard !source.reference.isEmpty, seen.insert(source.id).inserted else { return nil }
            var source = source
            source.channels = source.kind == .app ? 2 : min(Self.channelLimit, max(1, source.channels))
            source.volume = Self.clean(source.volume)
            source.links = source.links.filter {
                (0..<source.channels).contains($0.from) && (0..<copy.channels).contains($0.to)
            }
            return source
        }
        var outputs: Set<DeviceUID> = []
        copy.monitors = monitors.compactMap { monitor in
            guard !monitor.deviceUID.isEmpty, outputs.insert(monitor.deviceUID).inserted else { return nil }
            var monitor = monitor
            monitor.volume = Self.clean(monitor.volume)
            return monitor
        }
        return copy
    }

    private static func clean(_ volume: Float) -> Float { volume.isFinite ? min(1, max(0, volume)) : 0 }

    static func sanitized(_ list: [VirtualDevice]) -> [VirtualDevice] {
        var seen: Set<String> = []
        return Array(list.compactMap { $0.sanitized() }.filter { seen.insert($0.id).inserted }.prefix(limit))
    }
}

/// A list of which an entry that cannot be read costs only itself.
struct Tolerant<Item: Decodable>: Decodable {
    let items: [Item]

    private struct Entry: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        items = try decoder.singleValueContainer().decode([Entry].self).compactMap(\.item)
    }
}

extension DeviceInfo {
    /// One of our own virtual devices.
    public var isOurs: Bool { uid.hasPrefix(VirtualDevice.uidPrefix) }
}
