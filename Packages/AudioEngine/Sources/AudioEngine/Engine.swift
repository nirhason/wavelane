import AudioCore
import Foundation

public enum VolumeControlKind: Sendable, Equatable {
    /// The device has its own volume; we set it.
    case hardware
    /// The device has none; we scale the audio ourselves.
    case software
    case unavailable
}

public struct EndpointState: Sendable, Equatable {
    public var deviceUID: DeviceUID?
    /// Slider position 0...1.
    public var level: Float
    public var muted: Bool
    public var control: VolumeControlKind

    public init(deviceUID: DeviceUID?, level: Float, muted: Bool, control: VolumeControlKind) {
        self.deviceUID = deviceUID
        self.level = level
        self.muted = muted
        self.control = control
    }
}

/// Everything the UI shows, at one instant. Immutable; a change is a new one.
public struct EngineSnapshot: Sendable, Equatable {
    public var devices: [DeviceInfo]
    public var output: EndpointState
    public var input: EndpointState
    public var systemOutputUID: DeviceUID?
    public var capturePermission: CapturePermission
    public var softwareVolumeStatus: SessionStatus
    public var superVolumeKeysEnabled: Bool

    public init(
        devices: [DeviceInfo], output: EndpointState, input: EndpointState, systemOutputUID: DeviceUID?,
        capturePermission: CapturePermission, softwareVolumeStatus: SessionStatus, superVolumeKeysEnabled: Bool
    ) {
        self.devices = devices
        self.output = output
        self.input = input
        self.systemOutputUID = systemOutputUID
        self.capturePermission = capturePermission
        self.softwareVolumeStatus = softwareVolumeStatus
        self.superVolumeKeysEnabled = superVolumeKeysEnabled
    }
}

public enum EngineCommand: Sendable, Equatable {
    case selectDevice(DeviceUID, role: DeviceRole)
    case setOutputLevel(Float)
    case setOutputMuted(Bool)
    /// +1 / -1 per key press. A step is 1/16 of the slider; a fine step 1/64.
    case stepOutputLevel(Int, fine: Bool)
    case toggleOutputMute
    case setInputLevel(Float)
    case setInputMuted(Bool)
    case requestCapturePermission
    /// Try again after software volume was quarantined.
    case retrySoftwareVolume
    case systemWillSleep
    case systemDidWake
}

/// Facade over the audio graph. The UI sends commands and observes snapshots;
/// it never calls Core Audio directly.
///
/// Every command, event batch and watchdog tick runs to completion before the
/// next one starts, and each ends the same way: take the facts, plan, make
/// the running sessions match the plan, publish.
public actor Engine {
    public static let step: Float = 1.0 / 16
    public static let fineStep: Float = 1.0 / 64

    private let hal: any HALClient
    private let builder: any SessionBuilding
    private let store: ConfigStore
    private let reconciler: Reconciler
    private let watchdog: Watchdog
    private let debounce: Duration
    private let watchdogInterval: Duration?
    private let permissionProbe: Duration
    private let broadcaster = SnapshotBroadcaster()

    private var config = Config()
    private var halState = HALSnapshot()
    private var permission: CapturePermission = .notRequested
    private var plan: [SessionSpec] = []
    private var asleep = false
    private var started = false
    private var pendingEvents: [HALEvent] = []
    private var debounceTask: Task<Void, Never>?
    private var tasks: [Task<Void, Never>] = []

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        hal: any HALClient, sessions: any SessionBuilding, store: ConfigStore,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        debounce: Duration = .milliseconds(200),
        watchdogInterval: Duration? = .milliseconds(500),
        permissionProbe: Duration = .milliseconds(500)
    ) {
        self.hal = hal
        builder = sessions
        self.store = store
        self.debounce = debounce
        self.watchdogInterval = watchdogInterval
        self.permissionProbe = permissionProbe
        let reconciler = Reconciler(builder: sessions, now: now)
        self.reconciler = reconciler
        watchdog = Watchdog(
            reconciler: reconciler,
            otherAudioRunning: { (try? hal.snapshot().otherProcessesRunningOutput) ?? false },
            now: now
        )
    }

    /// The engine on the real system, storing its config in Application Support.
    public static func live() -> Engine {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let directory = support.appendingPathComponent(
            Bundle.main.bundleIdentifier ?? "dev.wavelane.app", isDirectory: true
        )
        return Engine(hal: SystemHAL(), sessions: SystemSessionBuilder(), store: ConfigStore(directory: directory))
    }

    /// ABI version of the linked realtime core, for diagnostics.
    public nonisolated var coreABIVersion: UInt32 { sc_core_abi_version() }

    /// Replays the latest snapshot to a new subscriber, then every change.
    public nonisolated var snapshots: AsyncStream<EngineSnapshot> { broadcaster.stream() }

    public func currentSnapshot() async -> EngineSnapshot { await makeSnapshot() }

    public func start() async {
        guard !started else { return }
        started = true
        await exclusive {
            self.config = self.store.load()
            self.refreshHAL()
            await self.replan()
            await self.publish()
        }
        let events = hal.events()
        tasks.append(Task { [weak self] in
            for await event in events { await self?.enqueue(event) }
        })
        if let watchdogInterval {
            tasks.append(Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: watchdogInterval)
                    await self?.tick()
                }
            })
        }
    }

    public func apply(_ command: EngineCommand) async {
        await exclusive { await self.perform(command) }
    }

    /// One watchdog round; the timer calls this twice a second.
    func tick() async {
        await exclusive {
            guard !self.asleep else { return }
            let observed = await self.watchdog.tick()
            if self.permission == .requesting, observed.values.contains(where: { $0.callbacks > 0 }) {
                self.permission = .granted
            }
            var retry = false
            for spec in self.plan where await self.reconciler.status(of: spec.identity) == .recovering {
                retry = true
            }
            if retry { await self.replan() }
            await self.publish()
        }
    }

    // MARK: Serialisation

    /// Runs `body` alone, in arrival order. An actor only protects its state
    /// between suspension points; this keeps a whole operation atomic.
    private func exclusive(_ body: () async -> Void) async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
        await body()
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // MARK: Events

    private func enqueue(_ event: HALEvent) {
        pendingEvents.append(event)
        guard debounceTask == nil else { return }
        debounceTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            await self?.flushEvents()
        }
    }

    private func flushEvents() async {
        await exclusive {
            self.debounceTask = nil
            let events = self.pendingEvents
            self.pendingEvents.removeAll()
            guard !events.isEmpty else { return }
            let restarted = events.contains(.serviceRestarted)
            // After a restart every Core Audio object we held is gone.
            if restarted { await self.reconciler.stopAll() }
            self.refreshHAL()
            if restarted || events.contains(.topologyChanged) { await self.replan() }
            await self.publish()
        }
    }

    // MARK: Commands

    private func perform(_ command: EngineCommand) async {
        switch command {
        case let .selectDevice(uid, role):
            try? hal.setDefaultDevice(uid, role: role)
            refreshHAL()
            await replan()
        case let .setOutputLevel(level):
            await setOutput(level: level)
        case let .setOutputMuted(muted):
            await setOutput(muted: muted)
        case let .stepOutputLevel(steps, fine):
            await setOutput(level: outputState().level + Float(steps) * (fine ? Self.fineStep : Self.step))
        case .toggleOutputMute:
            await setOutput(muted: !outputState().muted)
        case let .setInputLevel(level):
            guard level.isFinite, let device = halState.device(halState.defaultInput),
                  device.hasHardwareInputVolume else { break }
            try? hal.setHardwareLevel(min(1, max(0, level)), deviceUID: device.uid, scope: .input)
            refreshHAL()
        case let .setInputMuted(muted):
            guard let device = halState.device(halState.defaultInput), device.hasHardwareInputVolume else { break }
            try? hal.setHardwareMuted(muted, deviceUID: device.uid, scope: .input)
            refreshHAL()
        case .requestCapturePermission:
            await probePermission()
        case .retrySoftwareVolume:
            for spec in plan {
                if case .quarantined = await reconciler.status(of: spec.identity) {
                    await reconciler.rebuild(identity: spec.identity)
                }
            }
        case .systemWillSleep:
            asleep = true
            plan = []
            await reconciler.stopAll()
        case .systemDidWake:
            asleep = false
            await reconciler.stopAll()
            refreshHAL()
            await replan()
        }
        await publish()
    }

    private func setOutput(level raw: Float) async {
        guard raw.isFinite, let device = halState.device(halState.defaultOutput) else { return }
        let level = min(1, max(0, raw))
        if device.hasHardwareOutputVolume {
            try? hal.setHardwareLevel(level, deviceUID: device.uid, scope: .output)
            if level > 0, halState.hardwareOutputMuted == true {
                try? hal.setHardwareMuted(false, deviceUID: device.uid, scope: .output)
            }
            refreshHAL()
        } else if device.outputChannels > 0 {
            var entry = config.softwareVolume[device.uid] ?? .init(level: 1, muted: false)
            entry.level = level
            if level > 0 { entry.muted = false }      // moving the slider un-mutes, as the system does
            await store(entry, for: device.uid)
        }
    }

    private func setOutput(muted: Bool) async {
        guard let device = halState.device(halState.defaultOutput) else { return }
        if device.hasHardwareOutputVolume {
            try? hal.setHardwareMuted(muted, deviceUID: device.uid, scope: .output)
            refreshHAL()
        } else if device.outputChannels > 0 {
            var entry = config.softwareVolume[device.uid] ?? .init(level: 1, muted: false)
            entry.muted = muted
            await store(entry, for: device.uid)
        }
    }

    private func store(_ entry: Config.SoftwareVolume, for uid: DeviceUID) async {
        guard config.softwareVolume[uid] != entry else { return }
        config.softwareVolume[uid] = entry
        try? store.save(config)
        await replan()
    }

    /// Starts a unity-gain session for a moment: starting capture is what
    /// makes the system show its permission prompt.
    private func probePermission() async {
        guard await reconciler.running.isEmpty,
              let device = halState.device(halState.defaultOutput),
              device.outputChannels > 0, device.sampleRate.isFinite, device.sampleRate >= 1 else { return }
        let previous = permission
        permission = .requesting
        await publish()
        do {
            let session = try await builder.makeSession(
                SessionSpec(kind: .deviceVolume, deviceUID: device.uid, sampleRate: device.sampleRate, gain: 1)
            )
            try? await Task.sleep(for: permissionProbe)
            let captured = session.health().callbacks > 0
            await session.stop()
            permission = captured ? .granted : (previous == .denied ? .notRequested : previous)
        } catch SessionError.permissionDenied {
            permission = .denied
        } catch {
            permission = previous
        }
        await replan()
    }

    // MARK: Plan

    private func refreshHAL() {
        if let fresh = try? hal.snapshot() { halState = fresh }
    }

    private func replan() async {
        guard !asleep else { return }
        plan = GraphPlanner.plan(config: config, snapshot: halState, permission: permission)
        if permission == .notRequested, !plan.isEmpty, await reconciler.running.isEmpty {
            permission = .requesting
            await publish()
        }
        let failures = await reconciler.reconcile(plan)
        if failures.contains(where: { $0.error as? SessionError == .permissionDenied }) {
            permission = .denied
            plan = []
            await reconciler.reconcile([])
        } else if permission == .requesting, await reconciler.running.isEmpty {
            permission = .notRequested
        }
    }

    // MARK: Snapshot

    private func outputState() -> EndpointState {
        guard let device = halState.device(halState.defaultOutput) else {
            return EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable)
        }
        if device.hasHardwareOutputVolume {
            return EndpointState(
                deviceUID: device.uid, level: halState.hardwareOutputLevel ?? 0,
                muted: halState.hardwareOutputMuted ?? false, control: .hardware
            )
        }
        guard device.outputChannels > 0 else {
            return EndpointState(deviceUID: device.uid, level: 1, muted: false, control: .unavailable)
        }
        let entry = config.softwareVolume[device.uid] ?? .init(level: 1, muted: false)
        return EndpointState(deviceUID: device.uid, level: entry.level, muted: entry.muted, control: .software)
    }

    private func inputState() -> EndpointState {
        guard let device = halState.device(halState.defaultInput) else {
            return EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable)
        }
        guard device.hasHardwareInputVolume else {
            return EndpointState(deviceUID: device.uid, level: 1, muted: false, control: .unavailable)
        }
        return EndpointState(
            deviceUID: device.uid, level: halState.hardwareInputLevel ?? 0,
            muted: halState.hardwareInputMuted ?? false, control: .hardware
        )
    }

    private func makeSnapshot() async -> EngineSnapshot {
        var status = SessionStatus.inactive
        if let spec = plan.first { status = await reconciler.status(of: spec.identity) }
        return EngineSnapshot(
            devices: halState.devices, output: outputState(), input: inputState(),
            systemOutputUID: halState.systemOutput, capturePermission: permission,
            softwareVolumeStatus: status, superVolumeKeysEnabled: config.superVolumeKeysEnabled
        )
    }

    private func publish() async {
        broadcaster.publish(await makeSnapshot())
    }
}

/// Hands snapshots to any number of subscribers. A subscriber that falls
/// behind gets only the newest: the UI never needs a stale one.
final class SnapshotBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: EngineSnapshot?
    private var continuations: [UUID: AsyncStream<EngineSnapshot>.Continuation] = [:]

    func publish(_ snapshot: EngineSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        guard snapshot != latest else { return }
        latest = snapshot
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    func stream() -> AsyncStream<EngineSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            lock.lock()
            continuations[id] = continuation
            if let latest { continuation.yield(latest) }
            lock.unlock()
            continuation.onTermination = { [weak self] _ in self?.remove(id) }
        }
    }

    private func remove(_ id: UUID) {
        lock.lock()
        continuations[id] = nil
        lock.unlock()
    }
}
