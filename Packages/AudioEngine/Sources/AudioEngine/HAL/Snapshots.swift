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
    /// True only when the device exposes a volume control we can set.
    public let hasHardwareOutputVolume: Bool
    public let hasHardwareInputVolume: Bool
    public let isAlive: Bool

    public init(
        uid: DeviceUID, name: String, transport: Transport,
        outputChannels: Int, inputChannels: Int, sampleRate: Double,
        hasHardwareOutputVolume: Bool, hasHardwareInputVolume: Bool, isAlive: Bool
    ) {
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
    /// Hardware level and mute of the default input; nil without hardware volume.
    public var hardwareInputLevel: Float?
    public var hardwareInputMuted: Bool?
    /// True when any process other than this one is currently playing audio.
    public var otherProcessesRunningOutput: Bool

    public init(
        devices: [DeviceInfo] = [],
        defaultOutput: DeviceUID? = nil, defaultInput: DeviceUID? = nil, systemOutput: DeviceUID? = nil,
        hardwareOutputLevel: Float? = nil, hardwareOutputMuted: Bool? = nil,
        hardwareInputLevel: Float? = nil, hardwareInputMuted: Bool? = nil,
        otherProcessesRunningOutput: Bool = false
    ) {
        self.devices = devices
        self.defaultOutput = defaultOutput
        self.defaultInput = defaultInput
        self.systemOutput = systemOutput
        self.hardwareOutputLevel = hardwareOutputLevel
        self.hardwareOutputMuted = hardwareOutputMuted
        self.hardwareInputLevel = hardwareInputLevel
        self.hardwareInputMuted = hardwareInputMuted
        self.otherProcessesRunningOutput = otherProcessesRunningOutput
    }

    public func device(_ uid: DeviceUID?) -> DeviceInfo? {
        guard let uid else { return nil }
        return devices.first { $0.uid == uid }
    }
}
