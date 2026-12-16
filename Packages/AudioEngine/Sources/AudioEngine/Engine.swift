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

extension EngineSnapshot {
    /// The parts of the snapshot that come straight from the settings.
    func with(_ config: Config, chosenProfile: String? = nil) -> EngineSnapshot {
        var copy = self
        copy.outputPriority = config.outputPriority
        if let uid = copy.output.deviceUID, let device = copy.devices.first(where: { $0.uid == uid }),
           device.supportsOutputTone, !copy.safeMode {
            copy.outputToneAvailable = true
            copy.outputTone = config.outputTone[uid] ?? Tone()
        } else {
            copy.outputToneAvailable = false
            copy.outputTone = Tone()
        }
        copy.profiles = config.profiles.keys.sorted()
        let sounds = config.currentSounds
        let matching = copy.profiles.filter { config.profiles[$0] == sounds }
        copy.activeProfile = matching.first { $0 == chosenProfile } ?? matching.first
        return copy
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
    /// The apps that have a row, by name.
    public var apps: [AppState]
    /// True after two launches in a row that failed: no sound is touched
    /// until the user says so.
    public var safeMode: Bool
    /// The outputs the user prefers, most preferred first.
    public var outputPriority: [DeviceUID] = []
    /// The names of the saved profiles, in alphabetical order.
    public var profiles: [String] = []
    /// The profile that the apps sound like right now, if any.
    public var activeProfile: String?
    /// The equaliser and balance of the output in use.
    public var outputTone = Tone()
    /// False for an output that cannot be given one, and in Safe Mode.
    public var outputToneAvailable = false
    /// The volume of every output whose volume can be set, the one in use
    /// included. An output in software volume that is not in use carries
    /// only the apps that were sent to it.
    public var outputVolumes: [EndpointState] = []

    public init(
        devices: [DeviceInfo], output: EndpointState, input: EndpointState, systemOutputUID: DeviceUID?,
        capturePermission: CapturePermission, softwareVolumeStatus: SessionStatus, superVolumeKeysEnabled: Bool,
        apps: [AppState] = [], safeMode: Bool = false
    ) {
        self.devices = devices
        self.output = output
        self.input = input
        self.systemOutputUID = systemOutputUID
        self.capturePermission = capturePermission
        self.softwareVolumeStatus = softwareVolumeStatus
        self.superVolumeKeysEnabled = superVolumeKeysEnabled
        self.apps = apps
        self.safeMode = safeMode
    }
}

public enum EngineCommand: Sendable, Equatable {
    case selectDevice(DeviceUID, role: DeviceRole)
    /// `of`, here and below: the output the command was meant for. One that
    /// arrives after another output came into use is dropped; nil means the
    /// output in use.
    case setOutputLevel(Float, of: DeviceUID? = nil)
    case setOutputMuted(Bool, of: DeviceUID? = nil)
    /// The equaliser and balance of the output in use.
    /// `of`: the output the tone was set for. A tone that arrives after
    /// another output came into use is dropped; nil means the output in use.
    case setOutputTone(Tone, of: DeviceUID? = nil)
    /// +1 / -1 per key press. A step is 1/16 of the slider; a fine step 1/64.
    case stepOutputLevel(Int, fine: Bool)
    case toggleOutputMute
    /// The same two for any output, in use or not.
    case stepVolume(of: DeviceUID, Int, fine: Bool)
    case toggleMute(of: DeviceUID)
    case setInputLevel(Float)
    case setInputMuted(Bool)
    case requestCapturePermission
    /// Try again after software volume was quarantined.
    case retrySoftwareVolume
    /// An app's volume, 0...4 where 1 is 100%. Apps are named by bundle identifier.
    case setAppVolume(String, Float)
    case setAppMuted(String, Bool)
    case setAppPinned(String, Bool)
    case setAppHidden(String, Bool)
    /// Leave the app alone (never tap it), or stop leaving it alone.
    case setAppExcluded(String, Bool)
    /// Send the app's sound to this output, or, with nil, let it play
    /// wherever the app itself plays.
    case setAppOutput(String, DeviceUID?)
    /// Try again after an app's strip was quarantined.
    case retryApp(String)
    /// The mixer panel opened or closed. Level meters run only while it is open.
    case setPanelOpen(Bool)
    /// Start touching sound again after a start in Safe Mode.
    case leaveSafeMode
    /// The outputs the user prefers, most preferred first. Empty: the
    /// system chooses, as it does without this app.
    case setOutputPriority([DeviceUID])
    /// The equaliser and balance of one app.
    case setAppTone(String, Tone)
    /// Keep what every app sounds like now under this name.
    case saveProfile(String)
    /// Make every app sound as the profile says; apps it does not mention
    /// go back to plain.
    case applyProfile(String)
    case deleteProfile(String)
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
    /// Where an output comes back when nobody knows how loud it was.
    static let levelAfterSilence: Float = 0.25

    private let hal: any HALClient
    private let builder: any SessionBuilding
    private let store: ConfigStore
    private let reconciler: Reconciler
    private let watchdog: Watchdog
    private let debounce: Duration
    private let watchdogInterval: Duration?
    private let permissionProbe: @Sendable (_ keepOwnOutputAudible: Bool) async -> CapturePermission?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let ownPID: Int32
    private let broadcaster = SnapshotBroadcaster()
    /// Who is playing, as of the latest look at the system; the watchdog reads it.
    private let playback = PlaybackBox()

    /// The level meters of the running sessions, read straight from them.
    public nonisolated let meters = MeterBoard()

    private var config = Config()
    private var halState = HALSnapshot()
    /// The apps that have audio open, from the latest look at the system.
    private var groups: [AppGroup] = []
    /// Apps that have played since they opened audio: they keep their row.
    private var seenPlaying: Set<String> = []
    private var panelOpen = false
    private var permission: CapturePermission = .notRequested
    /// The probe in flight, if any. It runs outside `exclusive`: the system's
    /// prompt can stay on screen for as long as the user likes, and the
    /// engine must keep answering meanwhile.
    private var probeTask: Task<Void, Never>?
    /// Sessions are wanted but the permission is not known to be granted.
    private var needsPermission = false
    /// After a probe that could not tell: when to try again, and how long
    /// to wait after the next one.
    private var probeRetryAt: ContinuousClock.Instant?
    private var probeRetryDelay = Engine.firstProbeRetry
    private var ticks = 0

    static let firstProbeRetry: Duration = .seconds(2)
    static let longestProbeRetry: Duration = .seconds(60)
    /// With sessions running, the system is looked at afresh once in this
    /// many watchdog rounds (every 5 s), in case an event never came. In
    /// between, events keep the picture current: listing every process that
    /// has audio open costs about 20 ms, too much to do twice a second.
    static let ticksPerRefresh = 10
    /// A health line goes to the log once in this many watchdog rounds.
    static let ticksPerHealthLine = 120
    private var plan: [SessionSpec] = []
    private var asleep = false
    /// Until then outputs that come and go switch nothing; see `refreshHAL`.
    private var priorityQuietUntil: ContinuousClock.Instant?
    /// How long after waking, or after the audio service restarted, the
    /// order of preferred outputs is left out of it.
    static let priorityQuietPeriod: Duration = .seconds(30)
    /// How long an app's strip is kept after its settings stopped calling
    /// for one.
    static let lingerPeriod: Duration = .seconds(3)
    /// Apps whose strip is being kept that way, and until when.
    private var lingering: [String: ContinuousClock.Instant] = [:]
    /// The same for an output whose session was there only for its tone.
    /// Outputs turned down to nothing by the mute key, and from what level.
    private var silenced: [DeviceUID: Float] = [:]
    private var lingeringOutputs: [DeviceUID: ContinuousClock.Instant] = [:]
    /// The profile the user last saved or applied: of several that match
    /// what the apps sound like, this is the one shown as active.
    private var chosenProfile: String?
    private var started = false
    private var hasHALState = false
    private var safeMode: Bool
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
        permissionProbe: @escaping @Sendable (_ keepOwnOutputAudible: Bool) async -> CapturePermission? = { _ in nil },
        ownPID: Int32 = getpid(), safeMode: Bool = false
    ) {
        self.safeMode = safeMode
        self.hal = hal
        self.ownPID = ownPID
        builder = sessions
        self.store = store
        self.debounce = debounce
        self.watchdogInterval = watchdogInterval
        self.permissionProbe = permissionProbe
        self.now = now
        let reconciler = Reconciler(builder: sessions, now: now)
        self.reconciler = reconciler
        watchdog = Watchdog(reconciler: reconciler, facts: { [playback] in playback.facts }, now: now)
    }

    /// The engine on the real system, storing its config in Application Support.
    public static func live(safeMode: Bool = false) -> Engine {
        Engine(
            hal: SystemHAL(), sessions: SystemSessionBuilder(), store: ConfigStore(directory: supportDirectory),
            permissionProbe: { await CapturePermissionProbe.run(keepOwnOutputAudible: $0) },
            safeMode: safeMode
        )
    }

    /// Where the app keeps its settings.
    public static var supportDirectory: URL {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.wavelane.app", isDirectory: true)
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
            if self.safeMode { Log.engine.error("starting in Safe Mode: no sound is touched") }
            Log.engine.notice("started: core ABI \(sc_core_abi_version()), \(self.halState.devices.count) devices, output \(self.halState.defaultOutput.map { Log.tag($0) } ?? "none", privacy: .public)")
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
            self.ticks += 1
            if self.ticks % Self.ticksPerRefresh == 0, !(await self.reconciler.running.isEmpty) {
                self.refreshHAL()
                await self.replan()
            }
            let done = self.lingering.filter { self.now() >= $0.value }.map(\.key)
            let doneOutputs = self.lingeringOutputs.filter { self.now() >= $0.value }.map(\.key)
            if !done.isEmpty || !doneOutputs.isEmpty {
                for id in done { self.lingering[id] = nil }
                for uid in doneOutputs { self.lingeringOutputs[uid] = nil }
                await self.replan()
            }
            let observed = await self.watchdog.tick()
            if self.ticks % Self.ticksPerHealthLine == 0 {
                for (identity, health) in observed {
                    Log.engine.notice("health \(Log.name(ofSession: identity), privacy: .public): callbacks \(health.callbacks), peak \(health.inputPeak), NaN guard \(health.nanGuardHits), gaps \(health.gaps)")
                }
            }
            // A session that had to be rebuilt may be one whose permission
            // was taken away: it would run, mute, and deliver silence.
            if self.permission == .granted, !(await self.watchdog.rebuiltInLastTick).isEmpty {
                self.startProbe(recheck: true)
            }
            var retry = self.needsPermission && self.permission == .notRequested
            for spec in self.plan where await self.reconciler.status(of: spec.identity) == .recovering {
                retry = true
            }
            if retry { await self.replan() }
            await self.publish()
        }
    }

    /// Returns once no permission probe is in flight. For tests.
    func waitForProbe() async {
        await probeTask?.value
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
            // After a restart every Core Audio object we held is gone, and
            // the IDs we hold may already name something else.
            if restarted {
                await self.reconciler.abandonAll()
                self.priorityQuietUntil = self.now() + Self.priorityQuietPeriod
            }
            self.refreshHAL()
            // A volume slider being dragged sends several events a second;
            // only changes to what exists are worth a line in the log.
            if restarted {
                Log.engine.error("the audio service restarted")
            } else if events.contains(.topologyChanged) {
                let output = self.halState.defaultOutput.map { Log.tag($0) } ?? "none"
                Log.engine.notice("devices changed: \(self.halState.devices.count) devices, system output \(output, privacy: .public)")
            }
            if restarted || events.contains(.topologyChanged) || events.contains(.processesChanged) {
                await self.replan()
            }
            await self.publish()
        }
    }

    // MARK: Commands

    private func perform(_ command: EngineCommand) async {
        switch command {
        case let .selectDevice(uid, role):
            Log.engine.notice("select \(String(describing: role), privacy: .public): \(Log.tag(uid), privacy: .public)")
            try? hal.setDefaultDevice(uid, role: role)
            refreshHAL()
            await replan()
        case let .setOutputLevel(level, device):
            guard isOutputInUse(device) else { break }
            await setOutput(level: level)
        case let .setOutputMuted(muted, device):
            guard isOutputInUse(device) else { break }
            await setOutput(muted: muted)
        case let .setOutputTone(tone, device):
            await setOutput(tone: tone, of: device)
        case let .stepOutputLevel(steps, fine):
            await setOutput(level: outputState().level + Float(steps) * (fine ? Self.fineStep : Self.step))
        case .toggleOutputMute:
            if let uid = halState.defaultOutput { await toggleMute(of: uid) }
        case let .stepVolume(uid, steps, fine):
            // Nothing tells when the volume of an output that is not in use
            // was changed elsewhere: look before stepping from it.
            refreshHAL()
            let state = volumeState(of: uid)
            guard state.control != .unavailable else { break }
            await setLevel(state.level + Float(steps) * (fine ? Self.fineStep : Self.step), of: uid)
        case let .toggleMute(uid):
            refreshHAL()
            await toggleMute(of: uid)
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
            // A running session already has the permission, and a probe
            // beside it would only disturb what it plays.
            // And not in Safe Mode: the probe plays and listens to a sound.
            if !safeMode, await reconciler.running.isEmpty { startProbe(recheck: false) }
        case .retrySoftwareVolume:
            await retry { $0.kind == .deviceVolume }
        case let .setAppVolume(id, volume):
            guard volume.isFinite else { break }
            let clamped = min(BoostMapping.maximum, max(0, volume))
            await updateApp(id) {
                $0.volume = clamped
                if clamped > 0 { $0.muted = false }     // moving the slider un-mutes, as for the output
            }
        case let .setAppTone(id, tone):
            await updateApp(id) { $0.tone = tone.sanitized() }
        case let .setAppMuted(id, muted):
            await updateApp(id) { $0.muted = muted }
        case let .setAppPinned(id, pinned):
            await updateApp(id) { $0.pinned = pinned }
        case let .setAppHidden(id, hidden):
            await updateApp(id) { $0.hidden = hidden }
        case let .setAppExcluded(id, excluded):
            // Only an answer that differs from the default is the user's own.
            let byDefault = ExclusionPolicy.defaultReason(forBundleID: id) != nil
            await updateApp(id) { $0.excluded = excluded == byDefault ? nil : excluded }
        case let .setAppOutput(id, uid):
            Log.engine.notice("app output: \(uid.map { Log.tag($0) } ?? "its own", privacy: .public)")
            await updateApp(id) { $0.outputDeviceUID = uid?.isEmpty == false ? uid : nil }
        case let .retryApp(id):
            await retry { $0.kind == .app && $0.appID == id }
        case let .setPanelOpen(open):
            guard open != panelOpen else { break }
            panelOpen = open
            await replan()
        case let .saveProfile(raw):
            guard let name = Config.profileName(raw),
                  config.profiles[name] != nil || config.profiles.count < Config.profileLimit else { break }
            config.profiles[name] = config.currentSounds
            chosenProfile = name
            try? store.save(config)
        case let .applyProfile(name):
            guard let sounds = config.profiles[name] else { break }
            chosenProfile = name
            Log.engine.notice("applying a profile of \(sounds.count) app(s)")
            // Every app that sounds like anything now, and every app the
            // profile speaks of: the rest have nothing to change.
            for id in Set(config.apps.keys).union(sounds.keys) {
                var settings = config.apps[id] ?? AppSettings()
                settings.sound = sounds[id] ?? AppSound()
                config.apps[id] = settings.isDefault ? nil : settings
            }
            try? store.save(config)
            await replan()
        case let .deleteProfile(name):
            guard config.profiles.removeValue(forKey: name) != nil else { break }
            try? store.save(config)
        case let .setOutputPriority(list):
            config.outputPriority = Config.cleaned(list)
            try? store.save(config)
        case .leaveSafeMode:
            guard safeMode else { break }
            Log.engine.notice("leaving Safe Mode")
            safeMode = false
            refreshHAL()
            await replan()
        case .systemWillSleep:
            Log.engine.notice("sleep: stopping sessions")
            asleep = true
            plan = []
            await reconciler.stopAll()
        case .systemDidWake:
            Log.engine.notice("wake: planning afresh")
            asleep = false
            priorityQuietUntil = now() + Self.priorityQuietPeriod
            await reconciler.stopAll()
            refreshHAL()
            await replan()
        }
        await publish()
    }

    /// Whether a command meant for this output still means the output in
    /// use. The output may have changed while the command was on its way;
    /// nil is a command that named none.
    private func isOutputInUse(_ intended: DeviceUID?) -> Bool {
        intended == nil || intended == halState.defaultOutput
    }

    private func setOutput(level: Float) async {
        if let uid = halState.defaultOutput { await setLevel(level, of: uid) }
    }

    private func setLevel(_ raw: Float, of uid: DeviceUID) async {
        guard raw.isFinite, let device = halState.device(uid) else { return }
        let level = min(1, max(0, raw))
        silenced[uid] = nil
        if device.hasHardwareOutputVolume {
            try? hal.setHardwareLevel(level, deviceUID: device.uid, scope: .output)
            if level > 0, halState.hardwareOutputs[device.uid]?.muted == true {
                try? hal.setHardwareMuted(false, deviceUID: device.uid, scope: .output)
            }
            refreshHAL()
        } else if device.supportsSoftwareVolume {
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
        } else if device.supportsSoftwareVolume {
            var entry = config.softwareVolume[device.uid] ?? .init(level: 1, muted: false)
            entry.muted = muted
            await store(entry, for: device.uid)
        }
    }

    /// Mutes or un-mutes an output. Where a mute would not be heard, or
    /// could not be seen and undone, its level goes to nothing instead and
    /// comes back: an output with no mute switch, and one in software
    /// volume that is not in use (see `GraphPlanner.softwareGain`).
    private func toggleMute(of uid: DeviceUID) async {
        guard let device = halState.device(uid) else { return }
        let state = volumeState(of: uid)
        guard state.control != .unavailable else { return }
        if state.level == 0, let before = silenced[uid] {
            await setLevel(before, of: uid)
        } else if state.control == .hardware {
            do {
                try hal.setHardwareMuted(!state.muted, deviceUID: device.uid, scope: .output)
                refreshHAL()
            } catch {
                await silence(uid, at: state.level)
            }
        } else if uid == halState.defaultOutput {
            await setOutput(muted: !state.muted)
        } else {
            await silence(uid, at: state.level)
        }
    }

    private func silence(_ uid: DeviceUID, at level: Float) async {
        // Already at nothing, and nobody knows what it was before.
        guard level > 0 else { return await setLevel(Self.levelAfterSilence, of: uid) }
        await setLevel(0, of: uid)
        silenced[uid] = level
    }

    private func setOutput(tone raw: Tone, of intended: DeviceUID?) async {
        guard !safeMode, let device = halState.device(halState.defaultOutput), device.supportsOutputTone else { return }
        // A tone set for one output is never another's.
        guard isOutputInUse(intended) else { return }
        let tone = raw.sanitized()
        // A tone that says nothing is not kept.
        let stored = tone == Tone() ? nil : tone
        let before = config.outputTone[device.uid]
        guard stored != before else { return }
        // A session that was there only for the tone stays a moment: see `lingerPeriod`.
        if !tone.isFlat {
            lingeringOutputs[device.uid] = nil
        } else if before?.isFlat == false {
            lingeringOutputs[device.uid] = now() + Self.lingerPeriod
        }
        config.outputTone[device.uid] = stored
        try? store.save(config)
        await replan()
    }

    /// Changes one app's settings, saves them and brings the sessions in line.
    private func updateApp(_ id: String, _ change: (inout AppSettings) -> Void) async {
        guard !id.isEmpty else { return }
        let before = config.apps[id] ?? AppSettings()
        var settings = before
        change(&settings)
        if let group = groups.first(where: { $0.bundleID == id }) { settings.name = group.name }
        // Settings that say nothing are not kept; the remembered name alone is not a setting.
        let stored = settings.isDefault ? nil : settings
        guard stored != config.apps[id] else { return }
        // A strip that is no longer called for stays a moment: see `lingerPeriod`.
        if settings.changesSound {
            lingering[id] = nil
        } else if before.changesSound {
            lingering[id] = now() + Self.lingerPeriod
        }
        config.apps[id] = stored
        try? store.save(config)
        await replan()
    }

    private func retry(_ matches: (SessionSpec) -> Bool) async {
        for spec in plan where matches(spec) {
            if case .quarantined = await reconciler.status(of: spec.identity) {
                await reconciler.rebuild(identity: spec.identity)
            }
        }
    }

    private func store(_ entry: Config.SoftwareVolume, for uid: DeviceUID) async {
        guard config.softwareVolume[uid] != entry else { return }
        config.softwareVolume[uid] = entry
        try? store.save(config)
        await replan()
    }

    // MARK: Permission

    /// Starts the permission probe unless one is already running. The first
    /// probe ever is what makes the system show its prompt.
    ///
    /// `recheck` is for a permission that was granted and may have been
    /// taken away: the state stays as it is unless the answer is "refused",
    /// and the probe leaves this app's own output audible, because a session
    /// may be playing through it.
    private func startProbe(recheck: Bool) {
        guard probeTask == nil else { return }
        let previous = permission
        if !recheck { permission = .requesting }
        Log.engine.notice("permission probe started (recheck: \(recheck))")
        let probe = permissionProbe
        probeTask = Task { [weak self] in
            let verdict = await probe(recheck)
            await self?.finishProbe(verdict, previous: previous, recheck: recheck)
        }
    }

    private func finishProbe(_ verdict: CapturePermission?, previous: CapturePermission, recheck: Bool) async {
        await exclusive {
            self.probeTask = nil
            if recheck {
                if verdict == .denied { self.permission = .denied }
            } else {
                self.permission = verdict ?? previous
                if verdict == nil, self.permission == .notRequested {
                    // Could not tell (no usable output, a slow start): try
                    // again later, less and less often.
                    self.probeRetryAt = self.now().advanced(by: self.probeRetryDelay)
                    self.probeRetryDelay = min(self.probeRetryDelay * 2, Self.longestProbeRetry)
                } else {
                    self.probeRetryAt = nil
                    self.probeRetryDelay = Self.firstProbeRetry
                }
            }
            Log.engine.notice("permission probe: \(verdict.map { "\($0)" } ?? "inconclusive", privacy: .public); permission is now \(String(describing: self.permission), privacy: .public)")
            await self.replan()
            await self.publish()
        }
    }

    private var probeIsDue: Bool {
        guard let probeRetryAt else { return true }
        return now() >= probeRetryAt
    }

    // MARK: Plan

    private func refreshHAL() {
        guard var fresh = try? hal.snapshot() else { return }
        // Outputs came or went since the last look: the user's order of
        // preferred outputs may call for another one. Not at the first
        // look: starting the app is no reason to switch.
        // Nor asleep, nor just after waking or after the audio service came
        // back, when outputs vanish and return with nobody plugging anything
        // in; nor in Safe Mode, which changes nothing.
        let settled = priorityQuietUntil.map { now() >= $0 } ?? true
        if hasHALState, !asleep, !safeMode, settled, let preferred = DevicePriorityPolicy.choice(
            priority: config.outputPriority,
            outputsBefore: Self.outputs(of: halState), outputsNow: Self.outputs(of: fresh),
            defaultBefore: halState.defaultOutput, defaultNow: fresh.defaultOutput
        ) {
            Log.engine.notice("preferred output: switching to \(Log.tag(preferred), privacy: .public)")
            try? hal.setDefaultDevice(preferred, role: .output)
            fresh = (try? hal.snapshot()) ?? fresh
        }
        hasHALState = true
        halState = fresh
        groups = ProcessGrouper.groups(fresh.processes, ownPID: ownPID)
        // An app that lets go of audio altogether starts afresh next time.
        let present = Set(groups.map(\.bundleID))
        seenPlaying = seenPlaying.intersection(present).union(groups.filter(\.isPlaying).map(\.bundleID))
        playback.facts = PlaybackFacts(processes: fresh.processes, ownPID: ownPID)
    }

    private static func outputs(of snapshot: HALSnapshot) -> Set<DeviceUID> {
        Set(snapshot.devices.filter { $0.isAlive && $0.outputChannels > 0 }.map(\.uid))
    }

    private func replan() async {
        guard !asleep else { return }
        // Safe Mode: whatever the settings say, no sound is touched.
        guard !safeMode else {
            needsPermission = false
            plan = []
            await reconciler.reconcile([])
            return
        }
        // Keeping a strip never builds one: only an app whose strip is
        // running now, and whose moment has not passed, is kept. Anything
        // else that was waiting (the Mac slept, the app quit, it was left
        // alone, its strip failed) is forgotten here.
        let instant = now()
        let running = await reconciler.running.map(\.spec)
        let stripped = Set(running.compactMap { $0.kind == .app ? $0.appID : nil })
        lingering = lingering.filter { instant < $0.value && stripped.contains($0.key) }
        var keeping = Set(lingering.keys)
        // The same for an output: only one whose session is running now.
        let carried = Set(running.compactMap { $0.kind == .deviceVolume ? $0.deviceUID : nil })
        lingeringOutputs = lingeringOutputs.filter { instant < $0.value && carried.contains($0.key) }
        var keepingOutputs = Set(lingeringOutputs.keys)
        var wanted = GraphPlanner.wants(
            config: config, snapshot: halState, panelOpen: panelOpen, ownPID: ownPID,
            keeping: keeping, keepingOutputs: keepingOutputs
        )
        // A session is one output at one rate: when either changed, what
        // keeping asks for would be a new session. Whatever is planned only
        // because it is kept, and is not running, is let go.
        if !keeping.isEmpty || !keepingOutputs.isEmpty {
            let unkept = Set(GraphPlanner.wants(
                config: config, snapshot: halState, panelOpen: panelOpen, ownPID: ownPID
            ).map(\.identity))
            let live = Set(running.map(\.identity))
            let new = wanted.filter { !unkept.contains($0.identity) && !live.contains($0.identity) }
            if !new.isEmpty {
                for spec in new {
                    if spec.kind == .app, let appID = spec.appID { lingering[appID] = nil }
                    if spec.kind == .deviceVolume { lingeringOutputs[spec.deviceUID] = nil }
                }
                keeping = Set(lingering.keys)
                keepingOutputs = Set(lingeringOutputs.keys)
                wanted = GraphPlanner.wants(
                    config: config, snapshot: halState, panelOpen: panelOpen, ownPID: ownPID,
                    keeping: keeping, keepingOutputs: keepingOutputs
                )
            }
        }
        needsPermission = !wanted.isEmpty && permission != .granted
        // The answer has to be known before a session that mutes other apps
        // is started; the probe finds it out and comes back here.
        if needsPermission, permission == .notRequested, probeIsDue { startProbe(recheck: false) }
        plan = GraphPlanner.plan(
            config: config, snapshot: halState, permission: permission, panelOpen: panelOpen, ownPID: ownPID,
            keeping: keeping, keepingOutputs: keepingOutputs
        )
        let failures = await reconciler.reconcile(plan)
        if failures.contains(where: { $0.error as? SessionError == .permissionDenied }) {
            permission = .denied
            plan = []
            await reconciler.reconcile([])
        }
    }

    // MARK: Snapshot

    private func outputState() -> EndpointState { volumeState(of: halState.defaultOutput) }

    private func volumeState(of uid: DeviceUID?) -> EndpointState {
        guard let device = halState.device(uid) else {
            return EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable)
        }
        let isSilenced = silenced[device.uid] != nil
        if device.hasHardwareOutputVolume {
            let volume = halState.hardwareOutputs[device.uid]
            let level = volume?.level ?? 0
            return EndpointState(
                deviceUID: device.uid, level: level,
                muted: volume?.muted ?? false || (isSilenced && level == 0), control: .hardware
            )
        }
        // In Safe Mode nothing of ours runs, so the volume is not ours to
        // set: saying otherwise would take the volume keys and do nothing.
        guard device.supportsSoftwareVolume, !safeMode else {
            return EndpointState(deviceUID: device.uid, level: 1, muted: false, control: .unavailable)
        }
        let entry = config.softwareVolume[device.uid] ?? .init(level: 1, muted: false)
        // A stored mute counts only on the output in use.
        let muted = entry.muted && device.uid == halState.defaultOutput
        return EndpointState(
            deviceUID: device.uid, level: entry.level,
            muted: muted || (isSilenced && entry.level == 0), control: .software
        )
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
        var appStatuses: [String: SessionStatus] = [:]
        for spec in plan {
            switch spec.kind {
            case .deviceVolume: status = await reconciler.status(of: spec.identity)
            case .app: if let appID = spec.appID { appStatuses[appID] = await reconciler.status(of: spec.identity) }
            case .meter: break
            }
        }
        var snapshot = EngineSnapshot(
            devices: halState.devices, output: outputState(), input: inputState(),
            systemOutputUID: halState.systemOutput, capturePermission: permission,
            softwareVolumeStatus: status, superVolumeKeysEnabled: config.superVolumeKeysEnabled,
            apps: AppLister.rows(
                groups: groups, config: config, seenPlaying: seenPlaying, snapshot: halState, statuses: appStatuses
            ),
            safeMode: safeMode
        ).with(config, chosenProfile: chosenProfile)
        snapshot.outputVolumes = halState.devices.filter { $0.isAlive && $0.outputChannels > 0 }
            .map { volumeState(of: $0.uid) }
            .filter { $0.control != .unavailable }
        return snapshot
    }

    /// Every operation ends here, so the meters always read the sessions
    /// that are running now.
    private func publish() async {
        meters.set(await reconciler.running)
        broadcaster.publish(await makeSnapshot())
    }
}

/// The engine writes it, the watchdog reads it.
final class PlaybackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = PlaybackFacts(playing: [:])

    var facts: PlaybackFacts {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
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
