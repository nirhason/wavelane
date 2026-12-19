import CoreAudio
import Foundation

/// The real Core Audio HAL.
public final class SystemHAL: HALClient, @unchecked Sendable {
    // Listener state is touched only on `listenerQueue`.
    private let listenerQueue = DispatchQueue(label: "hal.listeners")
    private var continuation: AsyncStream<HALEvent>.Continuation?
    private var systemListeners: [Listener] = []
    private var deviceListeners: [Listener] = []
    private var processListeners: [AudioObjectID: [Listener]] = [:]

    private let resolver: ProcessOwnerResolver
    /// Who a process is does not change while it lives, and finding out is
    /// not free, so each is asked about once. Guarded by `identityLock`.
    private let identityLock = NSLock()
    private var identities = IdentityCache()

    public init() {
        resolver = .system
    }

    deinit {
        // Nothing else can reach the lists any more; each listener keeps
        // itself alive until its registration is truly over.
        (systemListeners + deviceListeners + processListeners.values.joined()).forEach { $0.remove() }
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
        snapshot.defaultOutput = try Self.defaultUID(kAudioHardwarePropertyDefaultOutputDevice)
        snapshot.defaultInput = try Self.defaultUID(kAudioHardwarePropertyDefaultInputDevice)
        snapshot.systemOutput = try Self.defaultUID(kAudioHardwarePropertyDefaultSystemOutputDevice)

        snapshot = levels(in: snapshot, outputs: Set(devices.map(\.uid)))
        snapshot.processes = try processes()
        let own = getpid()
        snapshot.devicesWithOtherOutput = snapshot.processes
            .filter { $0.isPlaying && $0.pid != own }
            .reduce(into: []) { $0.formUnion($1.outputDevices) }
        (snapshot.driver, snapshot.publishedDevices) = AudioDriver.state()
        return snapshot
    }

    public func levels(in snapshot: HALSnapshot, outputs: Set<DeviceUID>) -> HALSnapshot {
        var snapshot = snapshot
        for device in snapshot.devices where outputs.contains(device.uid)
            && (device.hasHardwareOutputVolume || device.uid == snapshot.defaultOutput) {
            guard let id = AudioObject.device(forUID: device.uid),
                  let elements = Self.volumeElements(id, scope: kAudioObjectPropertyScopeOutput) else { continue }
            let level = Self.level(id, scope: kAudioObjectPropertyScopeOutput, elements: elements)
            let muted = Self.muted(id, scope: kAudioObjectPropertyScopeOutput)
            if let level { snapshot.hardwareOutputs[device.uid] = HardwareVolume(level: level, muted: muted) }
            if device.uid == snapshot.defaultOutput {
                snapshot.hardwareOutputLevel = level
                snapshot.hardwareOutputMuted = muted
            }
        }
        if let uid = snapshot.defaultInput, let id = AudioObject.device(forUID: uid),
           let elements = Self.volumeElements(id, scope: kAudioObjectPropertyScopeInput) {
            snapshot.hardwareInputLevel = Self.level(id, scope: kAudioObjectPropertyScopeInput, elements: elements)
            snapshot.hardwareInputMuted = Self.muted(id, scope: kAudioObjectPropertyScopeInput)
        }
        return snapshot
    }

    /// Every process that has audio open, with the app each plays for.
    /// Throws when the list cannot be read: "no answer" taken for "no apps"
    /// would stop every app's strip and let it play at full level.
    private func processes() throws -> [AudioProcess] {
        let objects = try AudioObject.getArray(
            AudioObject.system, AudioObject.address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self
        )
        var result: [AudioProcess] = []
        var seen = Set<Int32>()
        for object in objects {
            let pid = (try? AudioObject.get(object, AudioObject.address(kAudioProcessPropertyPID), default: pid_t(0))) ?? 0
            guard pid > 0, seen.insert(pid).inserted else { continue }
            let bundleID = (try? AudioObject.getString(object, AudioObject.address(kAudioProcessPropertyBundleID))) ?? ""
            let running = (try? AudioObject.get(
                object, AudioObject.address(kAudioProcessPropertyIsRunningOutput), default: UInt32(0)
            )) ?? 0
            let devices = (try? AudioObject.getArray(
                object, AudioObject.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput),
                of: AudioObjectID.self
            )) ?? []
            let identity = identity(of: pid, bundleID: bundleID)
            result.append(AudioProcess(
                pid: pid, bundleID: bundleID, name: identity.name.isEmpty ? "process \(pid)" : identity.name,
                isApp: identity.isApp, isPlaying: running != 0,
                outputDevices: Set(devices.compactMap {
                    try? AudioObject.getString($0, AudioObject.address(kAudioDevicePropertyDeviceUID))
                }.filter { !$0.isEmpty && !$0.hasPrefix(SessionNaming.prefix) }),
                owner: identity.owner
            ))
        }
        identityLock.withLock { identities.keep(only: seen) }
        return result
    }

    private func identity(of pid: Int32, bundleID: String) -> ProcessIdentity {
        if let known = identityLock.withLock({ identities.settled(pid) }) { return known }
        let fresh = resolver.identity(of: pid, bundleID: bundleID)
        identityLock.withLock { identities.learn(fresh, about: pid) }
        return fresh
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
            isAlive: alive != 0,
            sampleRates: sampleRates(id)
        )
    }

    private static func sampleRates(_ id: AudioObjectID) -> [Double] {
        let ranges = (try? AudioObject.getArray(
            id, AudioObject.address(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self
        )) ?? []
        return SampleRates.offered(in: ranges.compactMap {
            $0.mMinimum <= $0.mMaximum ? $0.mMinimum...$0.mMaximum : nil
        })
    }

    /// Nil when there is no such device; throws when the system gave no
    /// answer, which is not the same.
    private static func defaultUID(_ selector: AudioObjectPropertySelector) throws -> DeviceUID? {
        let id = try AudioObject.get(
            AudioObject.system, AudioObject.address(selector), default: AudioObjectID(kAudioObjectUnknown)
        )
        guard id != kAudioObjectUnknown else { return nil }
        let uid = try AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID))
        return uid.isEmpty ? nil : uid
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

    // MARK: Commands

    private static func scope(_ scope: VolumeScope) -> AudioObjectPropertyScope {
        scope == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    private static func resolve(_ uid: DeviceUID) throws -> AudioObjectID {
        guard let id = AudioObject.device(forUID: uid) else {
            throw HALError(operation: "unknown device \(Log.tag(uid))", status: Int32(kAudioHardwareBadDeviceError))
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
            throw HALError(operation: "\(Log.tag(deviceUID)) has no hardware volume", status: Int32(kAudioHardwareUnknownPropertyError))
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

    public func setSampleRate(_ rate: Double, deviceUID: DeviceUID) throws {
        try AudioObject.set(
            try Self.resolve(deviceUID), AudioObject.address(kAudioDevicePropertyNominalSampleRate), Float64(rate)
        )
    }

    public func publish(_ devices: [PublishedDevice]) throws {
        try AudioDriver.publish(devices)
    }

    public func isRunningSomewhere(_ uid: DeviceUID) -> Bool {
        guard let id = AudioObject.device(forUID: uid) else { return false }
        let running = try? AudioObject.get(
            id, AudioObject.address(kAudioDevicePropertyDeviceIsRunningSomewhere), default: UInt32(0)
        )
        return (running ?? 0) != 0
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

    /// Our sessions go on running through silence, and the system counts
    /// running audio as a reason to keep the Mac awake. Whoever is really
    /// playing keeps it awake on their own account, so ours must not: without
    /// this the Mac never went to sleep by itself once something had played
    /// (seen 2026-12-16). It belongs to this process alone and changes
    /// nothing about the sound.
    private static func letTheMacSleep() {
        do {
            try AudioObject.set(
                AudioObject.system, AudioObject.address(kAudioHardwarePropertySleepingIsAllowed), UInt32(1)
            )
        } catch {
            Log.engine.error("could not allow sleep while audio runs: \(Log.describe(error))")
        }
    }

    private func registerAll() {
        Self.letTheMacSleep()
        if systemListeners.isEmpty {
            let system = AudioObject.system
            for selector in [
                kAudioHardwarePropertyDevices,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyDefaultSystemOutputDevice,
            ] {
                listen(system, AudioObject.address(selector), into: &systemListeners) { [weak self] in
                    // A default may have moved: follow it with the per-device listeners.
                    self?.registerDeviceListeners()
                    self?.continuation?.yield(.topologyChanged)
                }
            }
            listen(
                system, AudioObject.address(kAudioHardwarePropertyServiceRestarted), into: &systemListeners,
                atOnce: { ServiceEpoch.advance() }
            ) { [weak self] in
                Self.letTheMacSleep()
                self?.registerDeviceListeners()
                // Every process has a new object now, and a new object may
                // carry an old one's number: start over, or it would be
                // taken for one that is already listened to.
                self?.registerProcessListeners(startingOver: true)
                self?.continuation?.yield(.serviceRestarted)
            }
            listen(system, AudioObject.address(kAudioHardwarePropertyProcessObjectList), into: &systemListeners) {
                [weak self] in
                self?.registerProcessListeners()
                self?.continuation?.yield(.processesChanged)
            }
        }
        registerDeviceListeners()
        registerProcessListeners()
        // Whatever changed between the caller's first look and the listeners
        // above was announced to nobody: have it look once more.
        continuation?.yield(.topologyChanged)
    }

    /// One pair of listeners per process that has audio open: whether it is
    /// playing, and to which devices. Only processes that came or went are
    /// touched, so a busy browser does not make this churn.
    private func registerProcessListeners(startingOver: Bool = false) {
        if startingOver {
            processListeners.values.joined().forEach { $0.remove() }
            processListeners.removeAll()
        }
        let objects = Set((try? AudioObject.getArray(
            AudioObject.system, AudioObject.address(kAudioHardwarePropertyProcessObjectList), of: AudioObjectID.self
        )) ?? [])
        for (object, listeners) in processListeners where !objects.contains(object) {
            listeners.forEach { $0.remove() }
            processListeners[object] = nil
        }
        for object in objects where processListeners[object] == nil {
            var listeners: [Listener] = []
            for address in [
                AudioObject.address(kAudioProcessPropertyIsRunningOutput),
                AudioObject.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput),
            ] {
                listen(object, address, into: &listeners) { [weak self] in
                    self?.continuation?.yield(.processesChanged)
                }
            }
            processListeners[object] = listeners
        }
    }

    /// The listeners on the two default devices. They are replaced whenever
    /// a default may have moved; the ones on the system object never are.
    private func registerDeviceListeners() {
        deviceListeners.forEach { $0.remove() }
        deviceListeners.removeAll()

        let defaults: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeOutput),
            (kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeInput),
        ]
        var followed: Set<AudioObjectID> = []
        for (selector, scope) in defaults {
            guard let id = try? AudioObject.get(
                AudioObject.system, AudioObject.address(selector), default: AudioObjectID(kAudioObjectUnknown)
            ), id != kAudioObjectUnknown else { continue }

            for topology in [
                AudioObject.address(kAudioDevicePropertyDeviceIsAlive),
                AudioObject.address(kAudioDevicePropertyNominalSampleRate),
                AudioObject.address(kAudioDevicePropertyStreamConfiguration, scope: scope),
            ] {
                listen(id, topology, into: &deviceListeners) { [weak self] in
                    self?.continuation?.yield(.topologyChanged)
                }
            }
            for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
                listen(
                    id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element),
                    into: &deviceListeners
                ) { [weak self] in self?.continuation?.yield(.levelsChanged) }
            }
            listen(id, AudioObject.address(kAudioDevicePropertyMute, scope: scope), into: &deviceListeners) {
                [weak self] in self?.continuation?.yield(.levelsChanged)
            }
            followed.insert(id)
        }
        // A session may play to any output, and runs at that output's rate.
        let devices = (try? AudioObject.getArray(
            AudioObject.system, AudioObject.address(kAudioHardwarePropertyDevices), of: AudioObjectID.self
        )) ?? []
        for id in devices where !followed.contains(id) && Self.isSomeoneElses(id) {
            listen(id, AudioObject.address(kAudioDevicePropertyNominalSampleRate), into: &deviceListeners) {
                [weak self] in self?.continuation?.yield(.topologyChanged)
            }
        }
        // A virtual device of ours changes its number of channels in place,
        // keeping its object: only its streams say so. One turned off is
        // hidden, not taken away, and one turned on again shown.
        for id in devices where Self.isVirtual(id) {
            listen(id, AudioObject.address(kAudioDevicePropertyIsHidden), into: &deviceListeners) {
                [weak self] in self?.continuation?.yield(.topologyChanged)
            }
            for scope in [kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput] {
                listen(
                    id, AudioObject.address(kAudioDevicePropertyStreamConfiguration, scope: scope),
                    into: &deviceListeners
                ) { [weak self] in self?.continuation?.yield(.topologyChanged) }
            }
        }
    }

    /// One of the virtual devices the driver keeps for the user.
    private static func isVirtual(_ id: AudioObjectID) -> Bool {
        guard let uid = try? AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID)) else { return false }
        return uid.hasPrefix(VirtualDevice.uidPrefix)
    }

    /// Not one of the private devices our own sessions run on.
    private static func isSomeoneElses(_ id: AudioObjectID) -> Bool {
        guard let uid = try? AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID)) else { return false }
        return !uid.hasPrefix(SessionNaming.prefix)
    }

    private func listen(
        _ object: AudioObjectID, _ address: AudioObjectPropertyAddress, into list: inout [Listener],
        atOnce: @escaping @Sendable () -> Void = {}, _ handler: @escaping () -> Void
    ) {
        guard AudioObject.has(object, address) else { return }
        let listener = Listener(
            object: object, address: address, queue: listenerQueue, atOnce: atOnce, handler: handler
        )
        if listener.add() { list.append(listener) }
    }
}

/// One registered property listener.
///
/// Registered through the C function-pointer call on purpose. The block
/// variant cannot be undone from Swift: removing "the same" block reports
/// success and removes nothing (measured 2026-12-10), so every re-registration
/// left the old listener firing and the count doubled with each device change.
private final class Listener: @unchecked Sendable {
    private let object: AudioObjectID
    private let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    /// Runs on the system's own thread, ahead of everything that is queued.
    private let atOnce: @Sendable () -> Void
    private let handler: () -> Void
    private let lock = NSLock()

    /// A listener is registered at most once in its life.
    private enum State {
        case new
        /// The pointer handed to the system, which owns one reference to
        /// this object for as long as the registration lasts.
        case registered(UnsafeMutableRawPointer)
        case removed
    }
    private var state = State.new

    init(
        object: AudioObjectID, address: AudioObjectPropertyAddress, queue: DispatchQueue,
        atOnce: @escaping @Sendable () -> Void, handler: @escaping () -> Void
    ) {
        self.atOnce = atOnce
        self.object = object
        self.address = address
        self.queue = queue
        self.handler = handler
    }

    private var isRegistered: Bool {
        lock.withLock { if case .registered = state { true } else { false } }
    }

    /// Runs on a thread of the system's choosing.
    private static let proc: AudioObjectPropertyListenerProc = { _, _, _, context in
        guard let context else { return noErr }
        // Valid: the registration owns a reference, given back no sooner
        // than ten seconds after the system confirmed the removal. The local
        // below is a second, strong reference for the rest of this call.
        let listener = Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue()
        if listener.isRegistered { listener.atOnce() }
        listener.queue.async { if listener.isRegistered { listener.handler() } }
        return noErr
    }

    func add() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .new = state else { return false }
        let retained = Unmanaged.passRetained(self).toOpaque()
        var address = address
        guard AudioObjectAddPropertyListener(object, &address, Self.proc, retained) == noErr else {
            Unmanaged<Listener>.fromOpaque(retained).release()
            state = .removed
            return false
        }
        state = .registered(retained)
        return true
    }

    func remove() {
        let registered: UnsafeMutableRawPointer? = lock.withLock {
            guard case let .registered(pointer) = state else { return nil }
            // From here on the handler is never run again, whatever the
            // system does, and this listener can never be registered again.
            state = .removed
            return pointer
        }
        guard let registered else { return }
        var address = address
        let status = AudioObjectRemovePropertyListener(object, &address, Self.proc, registered)
        guard status == noErr else {
            // The object is gone, or the system refused. Either way it is
            // not known that the system has let go, so the reference is
            // kept for good: a few bytes, and it can never dangle.
            if status != kAudioHardwareBadObjectError {
                Log.engine.error("could not remove a listener from object \(self.object): \(status)")
            }
            return
        }
        let reference = Unmanaged<Listener>.fromOpaque(registered)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) { reference.release() }
    }
}
