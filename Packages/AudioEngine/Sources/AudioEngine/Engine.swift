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
        copy.corrections = config.corrections
        copy.virtualDevices = config.virtualDevices
        copy.alsoOutputs = config.alsoOutputs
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
    /// The headphone corrections, by the output each belongs to.
    public var corrections: [DeviceUID: HeadphoneCorrection] = [:]
    /// The outputs chosen to play along with the one in use, whether or not
    /// they are connected; the one in use may be among them.
    public var alsoOutputs: [DeviceUID] = []
    /// Those of them whose session keeps failing.
    public var alsoOutputsStopped: Set<DeviceUID> = []
    /// False for an output that cannot be given one, and in Safe Mode.
    public var outputToneAvailable = false
    /// The volume of every output whose volume can be set, the one in use
    /// included. An output in software volume that is not in use carries
    /// only the apps that were sent to it.
    public var outputVolumes: [EndpointState] = []

    /// The virtual devices the user has made, in the order they are shown.
    public var virtualDevices: [VirtualDevice] = []
    public var driver: DriverState = .missing
    /// The permission that everything in a virtual device needs besides.
    public var microphonePermission: CapturePermission = .notRequested
    /// The sources and listeners whose session keeps failing, by their key
    /// in `MeterBoard.readRouting`.
    public var routingStopped: Set<String> = []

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
    /// The correction for the headphones on an output, in use or not; nil
    /// takes it away.
    case setCorrection(HeadphoneCorrection?, of: DeviceUID)
    /// +1 / -1 per key press. A step is 1/16 of the slider; a fine step 1/64.
    case stepOutputLevel(Int, fine: Bool)
    case toggleOutputMute
    /// The volume of any output, in use or not.
    case setVolume(Float, of: DeviceUID)
    /// Which outputs play along with the one in use.
    case setAlsoOutputs([DeviceUID])
    /// The same two for any output, in use or not.
    case stepVolume(of: DeviceUID, Int, fine: Bool)
    case toggleMute(of: DeviceUID)
    /// Has the device work at this sample rate, one of those it offers.
    case setSampleRate(Double, of: DeviceUID)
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
    /// The outputs an app plays on besides its own.
    case setAppAlsoOutputs(String, [DeviceUID])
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
    /// Makes a virtual device, or changes the one with this identity.
    case setVirtualDevice(VirtualDevice)
    case removeVirtualDevice(String)
    /// Ask the system for the microphone, if it was never asked.
    case requestMicrophonePermission
    /// Try again after sessions of this virtual device were quarantined.
    case retryVirtualDevice(String)
    /// The routing window came to the front: see where the driver and the
    /// permissions stand.
    case lookAtRouting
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
    private let microphone: MicrophoneAccess
    /// Off for an engine on settings of its own, in a measurement: the
    /// user's virtual devices are not its to take away.
    private let ownsDriver: Bool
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
    private var microphonePermission: CapturePermission = .notRequested
    private var microphoneTask: Task<Void, Never>?
    /// Sessions are wanted but the permission is not known to be granted.
    private var needsPermission = false
    /// After a probe that could not tell: when to try again, and how long
    /// to wait after the next one.
    private var probeRetryAt: ContinuousClock.Instant?
    private var probeRetryDelay = Engine.firstProbeRetry
    /// Waits between the quiet checks that are still to come while the
    /// permission is refused.
    private var quietLooks: [Duration] = []
    /// After a refusal nobody clicked: it may have been a mistake.
    static let quietLooksAfterLosingIt: [Duration] = [.seconds(60), .seconds(300), .seconds(1800)]
    /// One check said the permission is gone. It is believed once a second
    /// one, at this moment, says the same: believing it turns everything the
    /// user has set off, and a check can be wrong when the Mac is busy.
    private var doubt: (checkAt: ContinuousClock.Instant, unclear: Int)?
    /// The same for a first "refused": when to ask quietly once more.
    private var secondLookAt: ContinuousClock.Instant?
    private var lastProbe: ContinuousClock.Instant?
    private var ticks = 0
    private var ticksSinceLook = 0
    /// The latest look at the system failed, so what is known may be old.
    private var needsLook = false

    static let firstProbeRetry: Duration = .seconds(2)
    static let longestProbeRetry: Duration = .seconds(60)
    static let doubtPeriod: Duration = .seconds(3)
    /// While the permission is refused, opening the panel checks it again,
    /// but not more often than this.
    static let probeSpacing: Duration = .seconds(10)
    /// The system is looked at afresh once in this many watchdog rounds, in
    /// case an event never came: every 10 s while sessions run and something
    /// plays, and once a minute otherwise. In between, events keep the
    /// picture current: listing every process that has audio open costs
    /// about 20 ms, too much to do twice a second.
    static let ticksPerRefresh = 20
    static let ticksPerIdleRefresh = 120
    /// A health line goes to the log once in this many watchdog rounds.
    static let ticksPerHealthLine = 120
    private var plan: [SessionSpec] = []
    /// The output the user has just chosen, until the system has moved to
    /// it: its session is kept ready although it is not in use yet.
    private var expected: (uid: DeviceUID, until: ContinuousClock.Instant)?
    static let expectedPeriod: Duration = .seconds(2)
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
    /// The outputs as of the latest look that was not in the middle of a
    /// change: what the order of preferred outputs compares with.
    private var settled: (outputs: Set<DeviceUID>, defaultOutput: DeviceUID?)?
    /// The devices as they were last written to the log.
    private var announced: (devices: [DeviceInfo], output: DeviceUID?)?
    private var saveFailed = false
    private var safeMode: Bool
    private var pendingEvents: [HALEvent] = []
    /// Answer once more after the debounce period, event or not.
    private var lookAgain = false
    /// How many answers in a row found the devices in the middle of a change.
    private var unsettledAnswers = 0
    /// After that many the devices are taken as they are. A session that
    /// cannot be built changes the list of devices each time it is tried, so
    /// without a limit the engine could be kept at it by its own attempts.
    static let unsettledLimit = 5
    /// The devices are not what they were, or could be looked at again after
    /// a time when they could not: sessions that were given up on deserve
    /// another try.
    private var devicesChanged = false
    /// Virtual devices the driver was told to take away or to give another
    /// number of channels: until the system shows them so, they are planned
    /// for as if they were unplugged.
    private var heldBack: [DeviceUID: Hold] = [:]
    struct Hold {
        /// The channels the device is to have; nil: it is to go.
        var channels: Int?
        /// In case the system never shows it so.
        var until: ContinuousClock.Instant
        /// The system already showed the device this way when the driver
        /// was told, so that look proves nothing: the driver may not have
        /// started yet. Only once it has been seen otherwise (as the driver
        /// works on it) does a look that shows it so count.
        var mustSeeItChange: Bool
    }
    /// How long a virtual device that changes is waited for.
    static let driverChangePeriod: Duration = .seconds(5)
    /// Before the driver changes a device, whoever does audio on it is given
    /// this long to stop, checked this often.
    static let idleWait: Duration = .seconds(1)
    static let idleCheck: Duration = .milliseconds(25)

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
        microphone: MicrophoneAccess = .always,
        ownPID: Int32 = getpid(), safeMode: Bool = false, ownsDriver: Bool = true
    ) {
        self.ownsDriver = ownsDriver
        self.safeMode = safeMode
        self.hal = hal
        self.ownPID = ownPID
        builder = sessions
        self.store = store
        self.debounce = debounce
        self.watchdogInterval = watchdogInterval
        self.permissionProbe = permissionProbe
        self.microphone = microphone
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
            microphone: .system,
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
            Log.engine.notice("started: core ABI \(sc_core_abi_version()), \(self.halState.devices.count) devices, output \(self.halState.defaultOutput.map { Log.tag($0) } ?? "none")")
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
                    // The tolerance lets the system wake up once for
                    // several things at a time.
                    try? await Task.sleep(for: watchdogInterval, tolerance: watchdogInterval / 5)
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
            self.ticksSinceLook += 1
            // Most rounds change nothing, and then there is nothing to say.
            var changed = false
            let idle = await self.reconciler.running.isEmpty || self.playback.facts.playing.isEmpty
            if self.needsLook || self.ticksSinceLook >= (idle ? Self.ticksPerIdleRefresh : Self.ticksPerRefresh) {
                self.refreshHAL()
                if !self.needsLook {
                    await self.replan()
                    changed = true
                }
            }
            // A virtual device the driver never finished changing.
            if self.heldBack.contains(where: { self.now() >= $0.value.until }) {
                self.refreshHAL()
                await self.replan()
                changed = true
            }
            if let expected = self.expected, self.now() >= expected.until {
                self.expected = nil
                await self.replan()
                changed = true
            }
            let done = self.lingering.filter { self.now() >= $0.value }.map(\.key)
            let doneOutputs = self.lingeringOutputs.filter { self.now() >= $0.value }.map(\.key)
            if !done.isEmpty || !doneOutputs.isEmpty {
                for id in done { self.lingering[id] = nil }
                for uid in doneOutputs { self.lingeringOutputs[uid] = nil }
                await self.replan()
                changed = true
            }
            let observed = await self.watchdog.tick()
            // Whoever captures sound has the permission.
            if observed.values.contains(where: { $0.inputPeak > 0 }) { self.doubt = nil }
            if self.ticks % Self.ticksPerHealthLine == 0 {
                for (identity, health) in observed {
                    Log.engine.notice("health \(Log.name(ofSession: identity)): callbacks \(health.callbacks), peak \(health.inputPeak), NaN guard \(health.nanGuardHits), gaps \(health.gaps)")
                }
            }
            if await self.watchdog.actedInLastTick { changed = true }
            // A session whose permission was taken away runs, mutes, and
            // delivers silence.
            if self.permission == .granted, await self.watchdog.wantsPermissionCheck {
                self.startProbe(.recheck)
            }
            self.lookAgainAtThePermission()
            var retry = self.needsPermission && self.permission == .notRequested
            if await self.reconciler.quarantineIsOver { retry = true }
            for spec in self.plan where await self.reconciler.status(of: spec.identity) == .recovering {
                retry = true
            }
            // Not while the system cannot be read: the next good look does it.
            if retry, !self.needsLook {
                await self.replan()
                changed = true
            }
            if changed { await self.publish() }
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

    /// The first event after a quiet spell is answered at once: an output
    /// the user has just moved to plays at full level until its session
    /// runs, and waiting would be heard. Whatever follows is gathered and
    /// answered once per debounce period.
    private func enqueue(_ event: HALEvent) {
        pendingEvents.append(event)
        guard debounceTask == nil else { return }
        debounceTask = Task { [weak self, debounce] in
            var first = true
            while await self?.flushEvents(first: first) == true {
                first = false
                try? await Task.sleep(for: debounce)
            }
        }
    }

    /// False once there was nothing left to answer.
    private func flushEvents(first: Bool) async -> Bool {
        var answered = false
        await exclusive {
            let events = self.pendingEvents
            let lookAgain = self.lookAgain
            self.pendingEvents.removeAll()
            self.lookAgain = false
            guard !events.isEmpty || lookAgain else {
                self.debounceTask = nil
                self.unsettledAnswers = 0
                return
            }
            answered = true
            // A volume slider being dragged sends several events a second.
            if !lookAgain, events.allSatisfy({ $0 == .levelsChanged }) {
                self.refreshLevels()
                await self.publish()
                return
            }
            let restarted = events.contains(.serviceRestarted)
            // After a restart every Core Audio object we held is gone, and
            // the IDs we hold may already name something else.
            if restarted {
                await self.reconciler.abandonStale()
                self.priorityQuietUntil = self.now() + Self.priorityQuietPeriod
            }
            if restarted { Log.engine.error("the audio service restarted") }
            // Devices come and go in several steps, and this answer may have
            // caught them halfway: it decides nothing for good, and there is
            // always another one after it.
            let changing = restarted || events.contains(.topologyChanged)
            let isSettled = !(first || changing) || self.unsettledAnswers >= Self.unsettledLimit
            self.unsettledAnswers = isSettled ? 0 : self.unsettledAnswers + 1
            self.refreshHAL(isSettled: isSettled)
            let failed = await self.replan(firstTry: !isSettled)
            if !isSettled {
                let leftovers = await self.reconciler.hasLeftovers
                self.lookAgain = changing || failed || leftovers
            }
            await self.publish()
        }
        return answered
    }

    // MARK: Commands

    private func perform(_ command: EngineCommand) async {
        switch command {
        case let .selectDevice(uid, role):
            Log.engine.notice("select \(String(describing: role)): \(Log.tag(uid))")
            // Ready before the sound moves there: the session waits, silent,
            // until something plays to its output.
            if role == .output, uid != halState.defaultOutput, halState.device(uid) != nil {
                expected = (uid, now().advanced(by: Self.expectedPeriod))
                await replan(firstTry: true)
            }
            do {
                try hal.setDefaultDevice(uid, role: role)
            } catch {
                Log.engine.error("could not select \(Log.tag(uid)): \(Log.describe(error))")
                expected = nil
            }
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
        case let .setCorrection(correction, uid):
            await set(correction: correction?.sanitized(), of: uid)
        case let .stepOutputLevel(steps, fine):
            await setOutput(level: outputState().level + Float(steps) * (fine ? Self.fineStep : Self.step))
        case .toggleOutputMute:
            if let uid = halState.defaultOutput { await toggleMute(of: uid) }
        case let .setVolume(level, uid):
            await setLevel(level, of: uid)
        case let .setAlsoOutputs(list):
            let cleaned = Config.cleaned(list)
            guard cleaned != config.alsoOutputs else { break }
            Log.engine.notice("playing along: \(cleaned.count) output(s)")
            config.alsoOutputs = cleaned
            save()
            await replan()
        case let .stepVolume(uid, steps, fine):
            // Nothing tells when the volume of an output that is not in use
            // was changed elsewhere: look before stepping from it.
            refreshLevels(of: uid)
            let state = volumeState(of: uid)
            guard state.control != .unavailable else { break }
            await setLevel(state.level + Float(steps) * (fine ? Self.fineStep : Self.step), of: uid)
        case let .toggleMute(uid):
            refreshLevels(of: uid)
            await toggleMute(of: uid)
        case let .setSampleRate(rate, uid):
            guard let device = halState.device(uid), device.sampleRates.contains(rate), device.sampleRate != rate else { break }
            Log.engine.notice("sample rate of \(Log.tag(uid)): \(rate)")
            do {
                try hal.setSampleRate(rate, deviceUID: uid)
            } catch {
                Log.engine.error("could not set the sample rate of \(Log.tag(uid)): \(Log.describe(error))")
            }
            refreshHAL()
            await replan()
        case let .setInputLevel(level):
            guard level.isFinite, let device = halState.device(halState.defaultInput),
                  device.hasHardwareInputVolume else { break }
            try? hal.setHardwareLevel(min(1, max(0, level)), deviceUID: device.uid, scope: .input)
            refreshLevels()
        case let .setInputMuted(muted):
            guard let device = halState.device(halState.defaultInput), device.hasHardwareInputVolume else { break }
            try? hal.setHardwareMuted(muted, deviceUID: device.uid, scope: .input)
            refreshLevels()
        case .requestCapturePermission:
            // A running session already has the permission, and a probe
            // beside it would only disturb what it plays.
            // And not in Safe Mode: the probe plays and listens to a sound.
            if !safeMode, await reconciler.running.isEmpty { startProbe(.ask) }
        case .retrySoftwareVolume:
            await retry { $0.kind == .deviceVolume || $0.kind == .mirror }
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
            Log.engine.notice("app output: \(uid.map { Log.tag($0) } ?? "its own")")
            await updateApp(id) { $0.outputDeviceUID = uid?.isEmpty == false ? uid : nil }
        case let .setAppAlsoOutputs(id, list):
            await updateApp(id) { $0.alsoOutputs = Config.cleaned(list) }
        case let .retryApp(id):
            await retry { ($0.kind == .app || $0.kind == .appCopy) && $0.appID == id }
        case let .setPanelOpen(open):
            guard open != panelOpen else { break }
            panelOpen = open
            await replan()
            if open { await checkThePermissionForTheUser() }
        case let .saveProfile(raw):
            guard let name = Config.profileName(raw),
                  config.profiles[name] != nil || config.profiles.count < Config.profileLimit else { break }
            config.profiles[name] = config.currentSounds
            chosenProfile = name
            save()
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
            save()
            await replan()
        case let .deleteProfile(name):
            guard config.profiles.removeValue(forKey: name) != nil else { break }
            save()
        case let .setVirtualDevice(device):
            guard let device = device.sanitized() else { break }
            if let index = config.virtualDevices.firstIndex(where: { $0.id == device.id }) {
                guard config.virtualDevices[index] != device else { break }
                config.virtualDevices[index] = device
            } else {
                guard config.virtualDevices.count < VirtualDevice.limit else { break }
                Log.engine.notice("a new virtual device of \(device.channels) channels")
                config.virtualDevices.append(device)
            }
            save()
            await replan()
        case let .removeVirtualDevice(id):
            guard config.virtualDevices.contains(where: { $0.id == id }) else { break }
            Log.engine.notice("a virtual device is removed")
            config.virtualDevices.removeAll { $0.id == id }
            save()
            await replan()
        case .requestMicrophonePermission:
            askForTheMicrophone()
        case let .retryVirtualDevice(id):
            let uid = VirtualDevice.uidPrefix + id
            await retry { $0.kind.isRouting && ($0.deviceUID == uid || $0.sourceUID == uid) }
        case .lookAtRouting:
            refreshHAL()
            await replan()
        case let .setOutputPriority(list):
            config.outputPriority = Config.cleaned(list)
            save()
        case .leaveSafeMode:
            guard safeMode else { break }
            Log.engine.notice("leaving Safe Mode")
            safeMode = false
            refreshHAL()
            await replan()
        case .systemWillSleep:
            // The sessions are left running. The Mac is not silent yet, and
            // without them whatever is playing would be let through at full
            // level for its last second, and for its first one after waking.
            Log.engine.notice("sleep: leaving the sessions as they are")
            asleep = true
        case .systemDidWake:
            Log.engine.notice("wake: building the sessions afresh")
            asleep = false
            priorityQuietUntil = now() + Self.priorityQuietPeriod
            doubt = nil
            await reconciler.forgetFailures()
            let carried = await reconciler.running.map(\.spec.identity)
            refreshHAL()
            // The devices are waking up as well: decide nothing for good
            // yet, and answer again in a moment.
            await replan(firstTry: true)
            enqueue(.topologyChanged)
            // Sleep may have left a session deaf. Each is replaced, the new
            // one first; where none can be built yet the old one stays, and
            // the watchdog sees to it if it is of no use any more.
            for identity in carried {
                await reconciler.rebuild(identity: identity, keepingOldOnFailure: true)
            }
            await watchdog.startOver()
            if permission == .denied, needsPermission { startProbe(.afterRefusal) }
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
            refreshLevels(of: uid)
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
            refreshLevels(of: device.uid)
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
                refreshLevels(of: uid)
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
        save()
        await replan()
    }

    private func set(correction: HeadphoneCorrection?, of uid: DeviceUID) async {
        let before = config.corrections[uid]
        guard !uid.isEmpty, correction != before else { return }
        // The session may have been there only for this: see `lingerPeriod`.
        if correction?.isHeard == true {
            lingeringOutputs[uid] = nil
        } else if before?.isHeard == true {
            lingeringOutputs[uid] = now() + Self.lingerPeriod
        }
        config.corrections[uid] = correction
        save()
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
        save()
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
        save()
        await replan()
    }

    // MARK: Permission

    private enum ProbeKind: String {
        /// The user is asked, or nobody knows yet.
        case ask
        /// It was granted and may have been taken away. The state stays as it
        /// is unless two answers say "refused", and the probe leaves this
        /// app's own output audible: a session may be playing through it.
        case recheck
        /// It was refused and may have been granted since. The state stays
        /// as it is unless the answer is "granted".
        case afterRefusal
    }

    /// Starts the permission probe unless one is already running. The first
    /// probe ever is what makes the system show its prompt.
    private func startProbe(_ kind: ProbeKind) {
        guard probeTask == nil else { return }
        let previous = permission
        if kind == .ask { permission = .requesting }
        lastProbe = now()
        Log.engine.notice("permission probe started (\(kind.rawValue))")
        let probe = permissionProbe
        probeTask = Task { [weak self] in
            let verdict = await probe(kind == .recheck)
            await self?.finishProbe(verdict, previous: previous, kind: kind)
        }
    }

    /// Asks a second time after a "refused", when the moment has come.
    private func lookAgainAtThePermission() {
        if let doubt, permission == .granted, now() >= doubt.checkAt { startProbe(.recheck) }
        guard permission == .denied else {
            secondLookAt = nil
            quietLooks = []
            return
        }
        // With nothing to capture now it waits, and is not forgotten.
        if let secondLookAt, now() >= secondLookAt, needsPermission, probeTask == nil {
            self.secondLookAt = nil
            startProbe(.afterRefusal)
        }
    }

    private func scheduleQuietLook() {
        guard secondLookAt == nil, !quietLooks.isEmpty else { return }
        secondLookAt = now().advanced(by: quietLooks.removeFirst())
    }

    /// The panel was opened. Somebody who hears nothing, or has just been to
    /// System Settings, opens it: a good moment to see where things stand.
    private func checkThePermissionForTheUser() async {
        guard !safeMode, lastProbe.map({ now() >= $0.advanced(by: Self.probeSpacing) }) ?? true else { return }
        if permission == .denied, needsPermission { startProbe(.afterRefusal) }
        if permission == .granted, await watchdog.hearsNothing { startProbe(.recheck) }
    }

    private func finishProbe(_ verdict: CapturePermission?, previous: CapturePermission, kind: ProbeKind) async {
        await exclusive {
            self.probeTask = nil
            switch kind {
            case .recheck:
                let next = self.now().advanced(by: Self.doubtPeriod)
                switch verdict {
                case .denied where self.doubt == nil:
                    self.doubt = (next, 0)
                case .denied:
                    self.doubt = nil
                    self.permission = .denied
                    self.quietLooks = Self.quietLooksAfterLosingIt
                    self.scheduleQuietLook()
                case nil:
                    // No answer settles nothing, but do not ask forever.
                    self.doubt = self.doubt.flatMap { $0.unclear < 2 ? (next, $0.unclear + 1) : nil }
                default:
                    self.doubt = nil
                }
            case .afterRefusal:
                if verdict == .granted { self.permission = .granted } else { self.scheduleQuietLook() }
            case .ask:
                self.doubt = nil
                self.secondLookAt = nil
                self.quietLooks = verdict == .denied ? [Self.doubtPeriod] : []
                self.scheduleQuietLook()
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
            Log.engine.notice("permission probe: \(verdict.map { "\($0)" } ?? "inconclusive"); permission is now \(String(describing: self.permission))")
            await self.replan()
            await self.publish()
        }
    }

    private var probeIsDue: Bool {
        guard let probeRetryAt else { return true }
        return now() >= probeRetryAt
    }

    /// The answer comes when the user gives it, so nothing waits for it.
    private func askForTheMicrophone() {
        guard microphoneTask == nil, microphonePermission == .notRequested else { return }
        microphonePermission = .requesting
        Log.engine.notice("asking for the microphone")
        let request = microphone.request
        microphoneTask = Task { [weak self] in
            let granted = await request()
            await self?.microphoneAnswered(granted)
        }
    }

    private func microphoneAnswered(_ granted: Bool) async {
        await exclusive {
            self.microphoneTask = nil
            self.microphonePermission = granted ? .granted : .denied
            Log.engine.notice("the microphone: \(granted ? "granted" : "refused")")
            await self.replan()
            await self.publish()
        }
    }

    /// For tests.
    func waitForMicrophone() async { await microphoneTask?.value }

    // MARK: Virtual devices

    /// Has the driver keep the devices the user wants, and no others. It is
    /// told once: what it says it was told is compared at every look. The
    /// devices then come and go like any other, with an event.
    ///
    /// A device that is to go, or to change its number of channels, is
    /// first let go of by every session of ours, and the driver is told
    /// only once nobody does audio on it: a device taken away under a
    /// running session hung the audio system for every app (seen
    /// 2026-12-19). A device that is only added, renamed, opened or closed
    /// is told at once.
    private func tellTheDriver() async {
        guard ownsDriver, !safeMode, !needsLook, halState.driver == .ready else { return }
        let wanted = config.virtualDevices.filter(\.isOn).map(PublishedDevice.init)
        guard wanted != halState.publishedDevices else { return }
        let doomed = Self.doomed(published: halState.publishedDevices, wanted: wanted)
        if !doomed.isEmpty {
            let stopped = await reconciler.stopSessions(touching: doomed)
            Log.engine.notice("stopped \(stopped) session(s) on \(doomed.count) virtual device(s) about to change")
            await waitUntilIdle(doomed)
        }
        do {
            try hal.publish(wanted)
            halState.publishedDevices = wanted
            Log.engine.notice("told the driver of \(wanted.count) virtual device(s)")
        } catch {
            Log.engine.error("could not tell the driver of the virtual devices: \(Log.describe(error))")
            return
        }
        // One that was to go and is wanted again is waited for as it now is.
        let revived = wanted.map(\.uid).filter { heldBack[$0] != nil }
        for uid in doomed.union(revived) {
            let channels = wanted.first { $0.uid == uid }?.channels
            heldBack[uid] = Hold(
                channels: channels, until: now().advanced(by: Self.driverChangePeriod),
                mustSeeItChange: Self.shows(halState.device(uid), channels: channels)
            )
        }
    }

    /// Whether the system shows the device as the driver was told: gone
    /// when `channels` is nil, otherwise there with that many each way.
    static func shows(_ device: DeviceInfo?, channels: Int?) -> Bool {
        guard let channels else { return device?.isAlive != true }
        guard let device, device.isAlive else { return false }
        return device.outputChannels == channels && device.inputChannels == channels
    }

    /// The published devices that the new list takes away, or gives another
    /// number of channels.
    static func doomed(published: [PublishedDevice], wanted: [PublishedDevice]) -> Set<DeviceUID> {
        let channels = Dictionary(wanted.map { ($0.uid, $0.channels) }, uniquingKeysWith: { first, _ in first })
        return Set(published.filter { channels[$0.uid] != $0.channels }.map(\.uid))
    }

    /// Waits, a second at most, until nobody does audio on these devices.
    /// Our own sessions are stopped by then; another app's may take a moment
    /// to notice, and one that never lets go must not keep the change from
    /// happening.
    private func waitUntilIdle(_ uids: Set<DeviceUID>) async {
        let checks = Int(Self.idleWait / Self.idleCheck)
        for check in 0...checks {
            let busy = uids.filter { hal.isRunningSomewhere($0) }
            if busy.isEmpty { return }
            if check == checks {
                Log.engine.error("\(busy.count) virtual device(s) still running after \(Self.idleWait); changing them anyway")
                return
            }
            try? await Task.sleep(for: Self.idleCheck)
        }
    }

    /// Lets go of the virtual devices that the system now shows as the
    /// driver was told, and of those waited for long enough.
    private func releaseHeldDevices() {
        let instant = now()
        for (uid, hold) in heldBack {
            if instant >= hold.until {
                Log.engine.error("virtual device \(Log.tag(uid)) did not change in time; building on it as it is")
                heldBack[uid] = nil
            } else if !Self.shows(halState.device(uid), channels: hold.channels) {
                heldBack[uid]?.mustSeeItChange = false
            } else if !hold.mustSeeItChange {
                Log.engine.notice("virtual device \(Log.tag(uid)) changed as the driver was told")
                heldBack[uid] = nil
            }
        }
    }

    /// The system as it is planned for: a virtual device the driver is
    /// still changing is not there. An app sent to it stays where it plays,
    /// with its own volume and that output's, as when a device is unplugged.
    private func plannedView() -> HALSnapshot {
        guard !heldBack.isEmpty else { return halState }
        var view = halState
        view.devices.removeAll { heldBack[$0.uid] != nil }
        return view
    }

    // MARK: Plan

    /// The volumes alone, of one output (the one in use unless named) and of
    /// the input in use.
    private func refreshLevels(of uid: DeviceUID? = nil) {
        halState = hal.levels(in: halState, outputs: Set([uid ?? halState.defaultOutput].compactMap(\.self)))
    }

    /// A fresh look at everything. If it fails, what was known stays, and the
    /// next round of the watchdog tries again: to take a failure for "there
    /// is nothing" would stop the sessions and let everything play at full
    /// level.
    ///
    /// `isSettled`: false in the middle of a change, when an output that is
    /// gone may be back in a moment and is no reason to switch.
    private func refreshHAL(isSettled: Bool = true) {
        var fresh: HALSnapshot
        do {
            fresh = try hal.snapshot()
        } catch {
            if !needsLook { Log.engine.error("could not look at the audio system: \(Log.describe(error))") }
            needsLook = true
            return
        }
        if needsLook { devicesChanged = true }
        needsLook = false
        ticksSinceLook = 0
        // Outputs came or went since the last look: the user's order of
        // preferred outputs may call for another one. Not at the first
        // look: starting the app is no reason to switch.
        // Nor asleep, nor just after waking or after the audio service came
        // back, when outputs vanish and return with nobody plugging anything
        // in; nor in Safe Mode, which changes nothing.
        let isQuiet = priorityQuietUntil.map { now() < $0 } ?? false
        if let settled, isSettled, !lookAgain, !asleep, !safeMode, !isQuiet, let preferred = DevicePriorityPolicy.choice(
            priority: config.outputPriority,
            outputsBefore: settled.outputs, outputsNow: Self.outputs(of: fresh),
            defaultBefore: settled.defaultOutput, defaultNow: fresh.defaultOutput
        ) {
            Log.engine.notice("preferred output: switching to \(Log.tag(preferred))")
            try? hal.setDefaultDevice(preferred, role: .output)
            fresh = (try? hal.snapshot()) ?? fresh
        }
        if isSettled, !lookAgain { settled = (Self.outputs(of: fresh), fresh.defaultOutput) }
        halState = fresh
        // Building a session of our own changes the list of devices too, so
        // most looks after such an event find nothing new.
        if let announced, announced.devices != fresh.devices || announced.output != fresh.defaultOutput {
            let output = fresh.defaultOutput.map { Log.tag($0) } ?? "none"
            Log.engine.notice("devices changed: \(fresh.devices.count) devices, system output \(output)")
            devicesChanged = true
        }
        announced = (fresh.devices, fresh.defaultOutput)
        if expected?.uid == fresh.defaultOutput { expected = nil }
        groups = ProcessGrouper.groups(fresh.processes, ownPID: ownPID)
        // An app that lets go of audio altogether starts afresh next time.
        let present = Set(groups.map(\.bundleID))
        seenPlaying = seenPlaying.intersection(present).union(groups.filter(\.isPlaying).map(\.bundleID))
        playback.facts = PlaybackFacts(processes: fresh.processes, ownPID: ownPID)
        // It may have been given or taken away in System Settings.
        if microphoneTask == nil { microphonePermission = microphone.status() }
    }

    private static func outputs(of snapshot: HALSnapshot) -> Set<DeviceUID> {
        Set(snapshot.devices.filter { $0.isAlive && $0.outputChannels > 0 }.map(\.uid))
    }

    /// The sessions of an output the user has chosen and the system has not
    /// moved to yet. Only its own volume and tone: the apps' strips stay
    /// where the apps still play.
    private func sessionsAhead(in view: HALSnapshot) -> [SessionSpec] {
        guard let expected, now() < expected.until, expected.uid != view.defaultOutput else { return [] }
        var ahead = view
        ahead.defaultOutput = expected.uid
        return GraphPlanner.plan(
            config: config, snapshot: ahead, permission: permission, panelOpen: panelOpen, ownPID: ownPID
        ).filter { $0.kind == .deviceVolume }
    }

    /// True when a session that is wanted could not be started. `firstTry`:
    /// see `Reconciler.reconcile`. Whoever asks, it is one as long as the
    /// devices are in the middle of a change, or could not be looked at: the
    /// answer that follows is the one that counts.
    @discardableResult
    private func replan(firstTry asked: Bool = false) async -> Bool {
        guard !asleep else { return false }
        let firstTry = asked || lookAgain || needsLook
        // Safe Mode: whatever the settings say, no sound is touched.
        guard !safeMode else {
            needsPermission = false
            plan = []
            await reconciler.reconcile([])
            return false
        }
        await tellTheDriver()
        releaseHeldDevices()
        let view = plannedView()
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
            config: config, snapshot: view, panelOpen: panelOpen, ownPID: ownPID,
            keeping: keeping, keepingOutputs: keepingOutputs
        )
        // A session is one output at one rate: when either changed, what
        // keeping asks for would be a new session. Whatever is planned only
        // because it is kept, and is not running, is let go.
        if !keeping.isEmpty || !keepingOutputs.isEmpty {
            let unkept = Set(GraphPlanner.wants(
                config: config, snapshot: view, panelOpen: panelOpen, ownPID: ownPID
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
                    config: config, snapshot: view, panelOpen: panelOpen, ownPID: ownPID,
                    keeping: keeping, keepingOutputs: keepingOutputs
                )
            }
        }
        if devicesChanged {
            devicesChanged = false
            await reconciler.forgetFailures()
        }
        needsPermission = !wanted.isEmpty && permission != .granted
        // The answer has to be known before a session that mutes other apps
        // is started; the probe finds it out and comes back here.
        if needsPermission, permission == .notRequested, probeIsDue { startProbe(.ask) }
        if microphonePermission == .notRequested, wanted.contains(where: \.needsMicrophone) { askForTheMicrophone() }
        plan = GraphPlanner.plan(
            config: config, snapshot: view, permission: permission, microphone: microphonePermission,
            panelOpen: panelOpen, ownPID: ownPID,
            keeping: keeping, keepingOutputs: keepingOutputs
        )
        let failures = await reconciler.reconcile(plan + sessionsAhead(in: view), firstTry: firstTry)
        if failures.contains(where: { $0.error as? SessionError == .permissionDenied }) {
            permission = .denied
            plan = []
            await reconciler.reconcile([])
            return false
        }
        return !failures.isEmpty
    }

    /// Writes the settings down. What cannot be written still holds until
    /// the app ends.
    private func save() {
        do {
            try store.save(config)
            saveFailed = false
        } catch {
            if !saveFailed { Log.engine.error("could not save the settings: \(error.localizedDescription)") }
            saveFailed = true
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
        var stopped: Set<DeviceUID> = []
        var routingStopped: Set<String> = []
        for spec in plan {
            switch spec.kind {
            case .deviceVolume: status = await reconciler.status(of: spec.identity)
            case .app:
                if let appID = spec.appID, appStatuses[appID] == nil { appStatuses[appID] = await reconciler.status(of: spec.identity) }
            case .appCopy:
                // Before the app's strip in the plan. What matters of a copy
                // is that it stopped: the row then offers to try again.
                let copy = await reconciler.status(of: spec.identity)
                if case .quarantined = copy, let appID = spec.appID { appStatuses[appID] = copy }
            case .mirror:
                if case .quarantined = await reconciler.status(of: spec.identity) { stopped.insert(spec.deviceUID) }
            case .feed, .monitor:
                if case .quarantined = await reconciler.status(of: spec.identity) { routingStopped.insert(spec.subject) }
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
        snapshot.alsoOutputsStopped = stopped
        snapshot.routingStopped = routingStopped
        snapshot.driver = halState.driver
        snapshot.microphonePermission = microphonePermission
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
