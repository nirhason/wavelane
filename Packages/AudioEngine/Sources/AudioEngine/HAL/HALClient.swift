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
    /// Everything there is to know now. Throws when a part that decides what
    /// runs could not be read; the caller then keeps what it knew.
    func snapshot() throws -> HALSnapshot
    /// `snapshot` with the hardware volumes read again, for these outputs and
    /// for the input in use: a small part of the cost of a fresh look.
    func levels(in snapshot: HALSnapshot, outputs: Set<DeviceUID>) -> HALSnapshot
    func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws
    func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws
    func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws
    /// The device takes the rate in its own time; an event tells when it has.
    func setSampleRate(_ rate: Double, deviceUID: DeviceUID) throws
    /// Tells the audio driver which virtual devices there are to be: these
    /// and no others. They appear in its own time; an event tells when.
    func publish(_ devices: [PublishedDevice]) throws
    /// Whether any process, this one included, is doing audio on the device
    /// right now. False for a device that is not there.
    func isRunningSomewhere(_ uid: DeviceUID) -> Bool
    func events() -> AsyncStream<HALEvent>
}
