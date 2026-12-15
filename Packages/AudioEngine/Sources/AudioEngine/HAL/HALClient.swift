/// What changed in the audio system. Deliberately coarse: the engine always
/// answers by taking a fresh snapshot, never by trusting the event's details.
public enum HALEvent: Sendable, Equatable {
    /// Devices, defaults, liveness, sample rate or stream layout changed.
    case topologyChanged
    /// A process opened or closed audio, or started or stopped playing.
    case processesChanged
    /// A volume or mute value changed.
    case levelsChanged
    /// coreaudiod restarted: every object ID held before this is invalid.
    case serviceRestarted
}

/// The engine's only door to Core Audio's device layer. Tests substitute a fake.
public protocol HALClient: Sendable {
    func snapshot() throws -> HALSnapshot
    func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws
    func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws
    func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws
    func events() -> AsyncStream<HALEvent>
}
