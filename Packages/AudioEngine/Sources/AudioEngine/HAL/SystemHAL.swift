import CoreAudio
import Foundation

/// The real Core Audio HAL.
public final class SystemHAL: HALClient, @unchecked Sendable {
    // Listener state is touched only on `listenerQueue`.
    private let listenerQueue = DispatchQueue(label: "hal.listeners")
    private var continuation: AsyncStream<HALEvent>.Continuation?
    private var registered: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []

    public init() {}

    deinit {
        for entry in registered {
            var address = entry.address
            AudioObjectRemovePropertyListenerBlock(entry.object, &address, listenerQueue, entry.block)
        }
    }

    // MARK: Snapshot

    public func snapshot() throws -> HALSnapshot {
        let system = AudioObject.system
        let ids = try AudioObject.getArray(
            system, AudioObject.address(kAudioHardwarePropertyDevices), of: AudioObjectID.self
        )
        var devices: [DeviceInfo] = []
        var seen = Set<DeviceUID>()
        for id in ids {
            guard let info = Self.describe(id), seen.insert(info.uid).inserted else { continue }
            devices.append(info)
        }

        var snapshot = HALSnapshot(devices: devices)
        snapshot.defaultOutput = Self.defaultUID(kAudioHardwarePropertyDefaultOutputDevice)
        snapshot.defaultInput = Self.defaultUID(kAudioHardwarePropertyDefaultInputDevice)
        snapshot.systemOutput = Self.defaultUID(kAudioHardwarePropertyDefaultSystemOutputDevice)

        if let uid = snapshot.defaultOutput, let id = AudioObject.device(forUID: uid),
           let elements = Self.volumeElements(id, scope: kAudioObjectPropertyScopeOutput) {
            snapshot.hardwareOutputLevel = Self.level(id, scope: kAudioObjectPropertyScopeOutput, elements: elements)
            snapshot.hardwareOutputMuted = Self.muted(id, scope: kAudioObjectPropertyScopeOutput)
        }
        if let uid = snapshot.defaultInput, let id = AudioObject.device(forUID: uid),
           let elements = Self.volumeElements(id, scope: kAudioObjectPropertyScopeInput) {
            snapshot.hardwareInputLevel = Self.level(id, scope: kAudioObjectPropertyScopeInput, elements: elements)
            snapshot.hardwareInputMuted = Self.muted(id, scope: kAudioObjectPropertyScopeInput)
        }
        snapshot.devicesWithOtherOutput = Self.devicesWithOtherOutput()
        return snapshot
    }

    private static func describe(_ id: AudioObjectID) -> DeviceInfo? {
        guard let uid = try? AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID)),
              !uid.isEmpty, !uid.hasPrefix(SessionNaming.prefix) else { return nil }
        let hidden = (try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyIsHidden), default: UInt32(0))) ?? 0
        guard hidden == 0 else { return nil }
        let name = (try? AudioObject.getString(id, AudioObject.address(kAudioObjectPropertyName))) ?? ""
        let transport = (try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyTransportType), default: UInt32(0))) ?? 0
        let rate = (try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyNominalSampleRate), default: Float64(0))) ?? 0
        let alive = (try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyDeviceIsAlive), default: UInt32(1))) ?? 1
        return DeviceInfo(
            uid: uid,
            name: name.isEmpty ? uid : name,
            transport: Transport(coreAudioCode: transport),
            outputChannels: AudioObject.channelCount(id, scope: kAudioObjectPropertyScopeOutput),
            inputChannels: AudioObject.channelCount(id, scope: kAudioObjectPropertyScopeInput),
            sampleRate: rate,
            hasHardwareOutputVolume: volumeElements(id, scope: kAudioObjectPropertyScopeOutput) != nil,
            hasHardwareInputVolume: volumeElements(id, scope: kAudioObjectPropertyScopeInput) != nil,
            isAlive: alive != 0
        )
    }

    private static func defaultUID(_ selector: AudioObjectPropertySelector) -> DeviceUID? {
        guard let id = try? AudioObject.get(
            AudioObject.system, AudioObject.address(selector), default: AudioObjectID(kAudioObjectUnknown)
        ), id != kAudioObjectUnknown else { return nil }
        let uid = try? AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID))
        return (uid?.isEmpty ?? true) ? nil : uid
    }

    /// The elements that carry a settable volume: the main element when the
    /// device has one, otherwise the first stereo pair. Nil when there is none.
    private static func volumeElements(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> [AudioObjectPropertyElement]? {
        let main = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope)
        if AudioObject.isSettable(id, main) { return [kAudioObjectPropertyElementMain] }
        let pair: [AudioObjectPropertyElement] = [1, 2]
        let settable = pair.filter {
            AudioObject.isSettable(id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: $0))
        }
        return settable.isEmpty ? nil : settable
    }

    private static func level(
        _ id: AudioObjectID, scope: AudioObjectPropertyScope, elements: [AudioObjectPropertyElement]
    ) -> Float? {
        let values = elements.compactMap {
            try? AudioObject.get(
                id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: $0),
                default: Float32(0)
            )
        }
        guard !values.isEmpty else { return nil }
        return min(1, max(0, values.reduce(0, +) / Float(values.count)))
    }

    private static func muted(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        let value = try? AudioObject.get(
            id, AudioObject.address(kAudioDevicePropertyMute, scope: scope), default: UInt32(0)
        )
        return (value ?? 0) != 0
    }

    /// The devices that some process other than this one is playing to now.
    private static func devicesWithOtherOutput() -> Set<DeviceUID> {
        let own = getpid()
        let processes = (try? AudioObject.getArray(
            AudioObject.system, AudioObject.address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self
        )) ?? []
        var result: Set<DeviceUID> = []
        for process in processes {
            let pid = (try? AudioObject.get(process, AudioObject.address(kAudioProcessPropertyPID), default: pid_t(0))) ?? 0
            guard pid != own else { continue }
            let running = (try? AudioObject.get(
                process, AudioObject.address(kAudioProcessPropertyIsRunningOutput), default: UInt32(0)
            )) ?? 0
            guard running != 0 else { continue }
            let devices = (try? AudioObject.getArray(
                process, AudioObject.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput),
                of: AudioObjectID.self
            )) ?? []
            for device in devices {
                if let uid = try? AudioObject.getString(device, AudioObject.address(kAudioDevicePropertyDeviceUID)) {
                    result.insert(uid)
                }
            }
        }
        return result
    }

    // MARK: Commands

    private static func scope(_ scope: VolumeScope) -> AudioObjectPropertyScope {
        scope == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    private static func resolve(_ uid: DeviceUID) throws -> AudioObjectID {
        guard let id = AudioObject.device(forUID: uid) else {
            throw HALError(operation: "unknown device \(uid)", status: Int32(kAudioHardwareBadDeviceError))
        }
        return id
    }

    public func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws {
        let id = try Self.resolve(uid)
        let selector: AudioObjectPropertySelector = switch role {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        case .systemOutput: kAudioHardwarePropertyDefaultSystemOutputDevice
        }
        try AudioObject.set(AudioObject.system, AudioObject.address(selector), id)
    }

    public func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws {
        let id = try Self.resolve(deviceUID)
        let halScope = Self.scope(scope)
        guard let elements = Self.volumeElements(id, scope: halScope) else {
            throw HALError(operation: "\(deviceUID) has no hardware volume", status: Int32(kAudioHardwareUnknownPropertyError))
        }
        let clamped = Float32(min(1, max(0, level)))
        for element in elements {
            try AudioObject.set(
                id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: halScope, element: element), clamped
            )
        }
    }

    public func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws {
        let id = try Self.resolve(deviceUID)
        try AudioObject.set(
            id, AudioObject.address(kAudioDevicePropertyMute, scope: Self.scope(scope)), UInt32(muted ? 1 : 0)
        )
    }

    // MARK: Events

    /// One stream at a time: a second call replaces the first subscriber.
    public func events() -> AsyncStream<HALEvent> {
        AsyncStream { continuation in
            listenerQueue.async { [weak self] in
                guard let self else { return }
                self.continuation?.finish()
                self.continuation = continuation
                self.registerAll()
            }
        }
    }

    private func registerAll() {
        for entry in registered {
            var address = entry.address
            AudioObjectRemovePropertyListenerBlock(entry.object, &address, listenerQueue, entry.block)
        }
        registered.removeAll()

        let system = AudioObject.system
        for selector in [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultSystemOutputDevice,
        ] {
            listen(system, AudioObject.address(selector)) { [weak self] in
                // A default may have moved: follow it with the per-device listeners.
                self?.registerAll()
                self?.continuation?.yield(.topologyChanged)
            }
        }
        listen(system, AudioObject.address(kAudioHardwarePropertyServiceRestarted)) { [weak self] in
            self?.registerAll()
            self?.continuation?.yield(.serviceRestarted)
        }

        let defaults: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeOutput),
            (kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeInput),
        ]
        for (selector, scope) in defaults {
            guard let id = try? AudioObject.get(
                system, AudioObject.address(selector), default: AudioObjectID(kAudioObjectUnknown)
            ), id != kAudioObjectUnknown else { continue }

            for topology in [
                AudioObject.address(kAudioDevicePropertyDeviceIsAlive),
                AudioObject.address(kAudioDevicePropertyNominalSampleRate),
                AudioObject.address(kAudioDevicePropertyStreamConfiguration, scope: scope),
            ] {
                listen(id, topology) { [weak self] in self?.continuation?.yield(.topologyChanged) }
            }
            for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
                listen(id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element)) {
                    [weak self] in self?.continuation?.yield(.levelsChanged)
                }
            }
            listen(id, AudioObject.address(kAudioDevicePropertyMute, scope: scope)) {
                [weak self] in self?.continuation?.yield(.levelsChanged)
            }
        }
    }

    private func listen(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ handler: @escaping () -> Void) {
        guard AudioObject.has(object, address) else { return }
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        var mutableAddress = address
        if AudioObjectAddPropertyListenerBlock(object, &mutableAddress, listenerQueue, block) == noErr {
            registered.append((object, address, block))
        }
    }
}
