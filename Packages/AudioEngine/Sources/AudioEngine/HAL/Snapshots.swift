import CoreAudio

public typealias DeviceUID = String

public enum DeviceRole: Sendable, Equatable {
    case output, input, systemOutput
}

public enum VolumeScope: Sendable, Equatable {
    case output, input
}

public enum Transport: String, Sendable, Equatable {
    case builtIn, usb, bluetooth, displayPort, hdmi, airPlay, virtual, aggregate, continuity, other

    public init(coreAudioCode code: UInt32) {
        switch code {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        case kAudioDeviceTransportTypeContinuityCaptureWired,
             kAudioDeviceTransportTypeContinuityCaptureWireless: self = .continuity
        default: self = .other
        }
    }
}

public struct DeviceInfo: Sendable, Equatable, Identifiable {
    public var id: DeviceUID { uid }
    public let uid: DeviceUID
    public let name: String
    public let transport: Transport
    public let outputChannels: Int
    public let inputChannels: Int
    public let sampleRate: Double
    /// The sample rates the device can be set to, lowest first.
    public let sampleRates: [Double]
    /// True only when the device exposes a volume control we can set.
    public let hasHardwareOutputVolume: Bool
    public let hasHardwareInputVolume: Bool
    public let isAlive: Bool

    public init(
        uid: DeviceUID, name: String, transport: Transport,
        outputChannels: Int, inputChannels: Int, sampleRate: Double,
        hasHardwareOutputVolume: Bool, hasHardwareInputVolume: Bool, isAlive: Bool,
        sampleRates: [Double] = []
    ) {
        self.sampleRates = sampleRates
        self.uid = uid
        self.name = name
        self.transport = transport
        self.outputChannels = outputChannels
        self.inputChannels = inputChannels
        self.sampleRate = sampleRate
        self.hasHardwareOutputVolume = hasHardwareOutputVolume
        self.hasHardwareInputVolume = hasHardwareInputVolume
        self.isAlive = isAlive
    }

    /// Whether this app can give the device a volume control of its own.
    ///
    /// An output that also has inputs is left out for now: its inputs join
    /// the session's aggregate device, and where the tap then sits among the
    /// input streams has not been measured. Guessing wrong would play the
    /// device's microphone through its speakers.
    public var supportsSoftwareVolume: Bool {
        isAlive && outputChannels > 0 && inputChannels == 0 && !hasHardwareOutputVolume
            && sampleRate.isFinite && sampleRate >= 1
    }

    /// Whether an app's own strip, or its meter, can run on this device.
    ///
    /// The same caution as for software volume: an output that also has
    /// inputs waits until the place of the tap among them has been measured.
    ///
    /// Our own virtual devices have inputs and are known: their one input
    /// stream comes first and the tap after it (spike 14).
    public var supportsAppSessions: Bool {
        isAlive && outputChannels > 0 && (inputChannels == 0 || isOurs) && sampleRate.isFinite && sampleRate >= 1
    }

    /// Whether the output can be given an equaliser and balance of its
    /// own. That takes a session of ours on it, whether or not it has a
    /// volume of its own; the same caution about inputs applies. A virtual
    /// device passes on what it gets.
    public var supportsOutputTone: Bool { supportsAppSessions && !isOurs }
}

/// The app a helper process works for.
public struct ProcessOwner: Sendable, Equatable {
    public let pid: Int32
    public let bundleID: String
    public let name: String

    public init(pid: Int32, bundleID: String, name: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
    }
}

/// One process that has audio open, as Core Audio lists it. A browser shows
/// up here as several: the app, and a helper for each thing that plays.
public struct AudioProcess: Sendable, Equatable {
    public let pid: Int32
    /// Empty when the process has none (a command-line tool).
    public let bundleID: String
    public let name: String
    /// An app in its own right, as opposed to a helper or a background service.
    public let isApp: Bool
    public let isPlaying: Bool
    public let outputDevices: Set<DeviceUID>
    /// Nil when the process is an app itself, or when nobody could tell.
    public let owner: ProcessOwner?

    public init(
        pid: Int32, bundleID: String, name: String, isApp: Bool, isPlaying: Bool,
        outputDevices: Set<DeviceUID>, owner: ProcessOwner?
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.isApp = isApp
        self.isPlaying = isPlaying
        self.outputDevices = outputDevices
        self.owner = owner
    }
}

/// The volume control a device has of its own.
public struct HardwareVolume: Sendable, Equatable {
    public var level: Float
    public var muted: Bool

    public init(level: Float, muted: Bool) {
        self.level = level
        self.muted = muted
    }
}

/// Everything the engine needs to know about the audio system at one instant.
public struct HALSnapshot: Sendable, Equatable {
    public var devices: [DeviceInfo]
    public var defaultOutput: DeviceUID?
    public var defaultInput: DeviceUID?
    public var systemOutput: DeviceUID?
    /// Hardware level and mute of the default output; nil without hardware volume.
    public var hardwareOutputLevel: Float?
    public var hardwareOutputMuted: Bool?
    /// The same for every output that has hardware volume, in use or not.
    /// Only the one in use is listened to: another may have moved since.
    public var hardwareOutputs: [DeviceUID: HardwareVolume] = [:]
    /// Hardware level and mute of the default input; nil without hardware volume.
    public var hardwareInputLevel: Float?
    public var hardwareInputMuted: Bool?
    /// The devices some process other than this one is currently playing to.
    public var devicesWithOtherOutput: Set<DeviceUID>
    /// Every process that has audio open, this app's own included.
    public var processes: [AudioProcess]
    /// The audio driver, and the virtual devices it was last told to have.
    public var driver: DriverState = .missing
    public var publishedDevices: [PublishedDevice] = []

    public init(
        devices: [DeviceInfo] = [],
        defaultOutput: DeviceUID? = nil, defaultInput: DeviceUID? = nil, systemOutput: DeviceUID? = nil,
        hardwareOutputLevel: Float? = nil, hardwareOutputMuted: Bool? = nil,
        hardwareInputLevel: Float? = nil, hardwareInputMuted: Bool? = nil,
        devicesWithOtherOutput: Set<DeviceUID> = [],
        processes: [AudioProcess] = []
    ) {
        self.devices = devices
        self.defaultOutput = defaultOutput
        self.defaultInput = defaultInput
        self.systemOutput = systemOutput
        self.hardwareOutputLevel = hardwareOutputLevel
        self.hardwareOutputMuted = hardwareOutputMuted
        self.hardwareInputLevel = hardwareInputLevel
        self.hardwareInputMuted = hardwareInputMuted
        self.devicesWithOtherOutput = devicesWithOtherOutput
        self.processes = processes
    }

    public func device(_ uid: DeviceUID?) -> DeviceInfo? {
        guard let uid else { return nil }
        return devices.first { $0.uid == uid }
    }
}
