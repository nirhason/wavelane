import CoreAudio
import Foundation

/// Where the audio driver stands, which the virtual devices live in.
public enum DriverState: Sendable, Equatable {
    /// Not on this Mac.
    case missing
    /// Installed, and the audio service has not taken it in.
    case notLoaded
    /// One that this version of the app cannot talk to.
    case outdated
    case ready
}

/// A virtual device as the driver is told of it.
public struct PublishedDevice: Sendable, Equatable {
    public var uid: DeviceUID
    public var name: String
    public var channels: Int
    public var isOpen: Bool

    public init(uid: DeviceUID, name: String, channels: Int, isOpen: Bool) {
        self.uid = uid
        self.name = name
        self.channels = channels
        self.isOpen = isOpen
    }

    public init(_ device: VirtualDevice) {
        self.init(uid: device.uid, name: device.name, channels: device.channels, isOpen: device.isOpen)
    }
}

/// How the app and the driver talk: see `Driver/DeviceList.hpp` and
/// `Driver/Driver.cpp` for the other side.
enum DriverProtocol {
    static let version = "1"
    static let bundleID = "dev.wavelane.driver"
    static let path = "/Library/Audio/Plug-Ins/HAL/WavelaneAudio.driver"

    static let versionProperty: AudioObjectPropertySelector = code("wlvr")
    static let listProperty: AudioObjectPropertySelector = code("wlls")

    private static func code(_ text: String) -> AudioObjectPropertySelector {
        text.utf8.reduce(0) { $0 << 8 | AudioObjectPropertySelector($1) }
    }

    static func text(for devices: [PublishedDevice]) throws -> String {
        let list: [[String: Any]] = devices.map {
            ["uid": $0.uid, "name": $0.name, "channels": $0.channels, "open": $0.isOpen]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        return String(decoding: data, as: UTF8.self)
    }

    static func devices(from text: String) -> [PublishedDevice]? {
        guard let list = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [[String: Any]]
        else { return nil }
        return list.compactMap { entry in
            guard let uid = entry["uid"] as? String, let name = entry["name"] as? String,
                  let channels = entry["channels"] as? Int, let isOpen = entry["open"] as? Bool else { return nil }
            return PublishedDevice(uid: uid, name: name, channels: channels, isOpen: isOpen)
        }
    }
}

/// The driver on the real system.
enum AudioDriver {
    private static func plugIn() -> AudioObjectID? {
        AudioObject.translate(kAudioHardwarePropertyTranslateBundleIDToPlugIn, DriverProtocol.bundleID)
    }

    static func state() -> (state: DriverState, devices: [PublishedDevice]) {
        guard let plugIn = plugIn() else {
            return (FileManager.default.fileExists(atPath: DriverProtocol.path) ? .notLoaded : .missing, [])
        }
        guard (try? AudioObject.getString(plugIn, AudioObject.address(DriverProtocol.versionProperty)))
            == DriverProtocol.version else { return (.outdated, []) }
        let text = (try? AudioObject.getString(plugIn, AudioObject.address(DriverProtocol.listProperty))) ?? ""
        return (.ready, DriverProtocol.devices(from: text) ?? [])
    }

    static func publish(_ devices: [PublishedDevice]) throws {
        guard let plugIn = plugIn() else { throw HALError(operation: "find the audio driver", status: -1) }
        try AudioObject.setString(
            plugIn, AudioObject.address(DriverProtocol.listProperty), DriverProtocol.text(for: devices)
        )
    }
}
