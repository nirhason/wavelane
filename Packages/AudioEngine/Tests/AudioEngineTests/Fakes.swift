@testable import AudioEngine
import Foundation

/// A clock the test moves by hand.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    var now: ContinuousClock.Instant {
        lock.withLock { instant }
    }

    func advance(by duration: Duration) {
        lock.withLock { instant = instant.advanced(by: duration) }
    }
}

/// What the fake sessions were asked to do, in order, across all of them.
final class SessionEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    var all: [String] { lock.withLock { entries } }
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    func clear() { lock.withLock { entries.removeAll() } }
}

final class FakeSession: RunningSession, @unchecked Sendable {
    private let lock = NSLock()
    private var current: SessionSpec
    private var gains: [Float] = []
    private var tones: [Tone] = []
    private var outputTones: [Tone] = []
    private var stops = 0
    private var abandons = 0
    private var fakeCallbacks: UInt64 = 0
    private var fakePeak: Float = 0
    private var processLists: [[Int32]] = []
    private var fakeMeter = MeterLevel.silent
    private var meterReads = 0

    private let events: SessionEvents?

    init(spec: SessionSpec, events: SessionEvents? = nil) {
        current = spec
        self.events = events
    }

    /// Every list handed to `setProcesses`, oldest first.
    var setProcessesCalls: [[Int32]] { lock.withLock { processLists } }
    var meterReadCount: Int { lock.withLock { meterReads } }

    /// What the next `meter()` reports; like the real one, it is read once.
    func reportMeter(_ level: MeterLevel) { lock.withLock { fakeMeter = level } }

    func setProcesses(_ processes: [Int32]) {
        lock.withLock { current.processes = processes; processLists.append(processes) }
        events?.add("processes \(current.subject) \(processes)")
    }

    func meter() -> MeterLevel {
        lock.withLock {
            meterReads += 1
            defer { fakeMeter = .silent }
            return fakeMeter
        }
    }

    var spec: SessionSpec { lock.withLock { current } }
    var setGainCalls: [Float] { lock.withLock { gains } }
    var stopCount: Int { lock.withLock { stops } }
    var abandonCount: Int { lock.withLock { abandons } }

    /// What the next `health()` reports.
    func report(callbacks: UInt64, inputPeak: Float) {
        lock.withLock { fakeCallbacks = callbacks; fakePeak = inputPeak }
    }

    func setGain(_ gain: Float) {
        lock.withLock { current.gain = gain; gains.append(gain) }
    }

    /// Every tone handed to `setTone`, oldest first.
    var setToneCalls: [Tone] { lock.withLock { tones } }

    func setTone(_ tone: Tone) {
        lock.withLock { current.tone = tone; tones.append(tone) }
    }

    /// Every tone handed to `setOutputTone`, oldest first.
    var setOutputToneCalls: [Tone] { lock.withLock { outputTones } }

    func setOutputTone(_ tone: Tone) {
        lock.withLock { current.outputTone = tone; outputTones.append(tone) }
    }

    /// Every matrix handed to `setRoutes`, oldest first.
    var setRoutesCalls: [[UInt64]] { lock.withLock { routes } }
    private var routes: [[UInt64]] = []

    func setRoutes(_ routes: [UInt64]) {
        lock.withLock { current.routing?.routes = routes; self.routes.append(routes) }
    }

    func setCorrection(_ correction: HeadphoneCorrection?) {
        lock.withLock { current.correction = correction }
        events?.add("correction \(current.subject) \(correction?.name ?? "none")")
    }

    func health() -> SessionHealth {
        lock.withLock { SessionHealth(callbacks: fakeCallbacks, inputPeak: fakePeak, nanGuardHits: 0) }
    }

    /// The audio service restarted: from here on nothing may be called on it.
    var isStale: Bool { lock.withLock { stale } }
    private var stale = false
    func goStale() { lock.withLock { stale = true } }

    func stop() async {
        if isStale { return abandon() }
        lock.withLock { stops += 1 }
        events?.add("stop \(current.subject)")
    }

    func abandon() {
        lock.withLock { abandons += 1 }
    }
}

final class FakeSessionBuilder: SessionBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeSession] = []
    private var attempts = 0
    private var error: (any Error)?
    private var failingKinds: Set<SessionSpec.Kind> = []
    let events = SessionEvents()

    /// Builds of these kinds fail, whatever `failWith` says.
    func fail(kinds: Set<SessionSpec.Kind>) { lock.withLock { failingKinds = kinds } }

    /// Sessions built successfully, oldest first.
    var sessions: [FakeSession] { lock.withLock { made } }
    /// The audio service restarts: every session built so far is dead.
    func simulateServiceRestart() { sessions.forEach { $0.goStale() } }
    /// Every call to `makeSession`, including the ones that threw.
    var makeCount: Int { lock.withLock { attempts } }

    func failWith(_ error: (any Error)?) {
        lock.withLock { self.error = error }
    }

    func makeSession(_ spec: SessionSpec) async throws -> any RunningSession {
        try lock.withLock {
            attempts += 1
            if let error { throw error }
            if failingKinds.contains(spec.kind) { throw HALError(operation: "fake build", status: -1) }
            let session = FakeSession(spec: spec, events: events)
            made.append(session)
            events.add("start \(spec.subject) \(spec.processes)")
            return session
        }
    }
}

func deviceVolumeSpec(
    _ uid: DeviceUID = "dell", rate: Double = 48_000, gain: Float = 0.5, leavingOut processes: [Int32] = []
) -> SessionSpec {
    SessionSpec(kind: .deviceVolume, deviceUID: uid, sampleRate: rate, gain: gain, processes: processes)
}

func appSpec(
    _ appID: String = "music", on uid: DeviceUID = "dell", gain: Float = 0.5, processes: [Int32] = [10]
) -> SessionSpec {
    SessionSpec(kind: .app, deviceUID: uid, sampleRate: 48_000, gain: gain, appID: appID, processes: processes)
}

func meterSpec(_ appID: String = "music", on uid: DeviceUID = "dell", processes: [Int32] = [10]) -> SessionSpec {
    SessionSpec(kind: .meter, deviceUID: uid, sampleRate: 48_000, gain: 0, appID: appID, processes: processes)
}

/// A HAL the test scripts. Three devices: built-in speakers with hardware
/// volume, a DisplayPort monitor without, and a USB microphone.
final class FakeHAL: HALClient, @unchecked Sendable {
    static let builtIn = DeviceInfo(
        uid: "builtin", name: "Speakers", transport: .builtIn, outputChannels: 2, inputChannels: 0,
        sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
    )
    static let dell = DeviceInfo(
        uid: "dell", name: "DELL", transport: .displayPort, outputChannels: 2, inputChannels: 0,
        sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
    )
    /// An output with a microphone of its own and no hardware volume.
    static let headset = DeviceInfo(
        uid: "headset", name: "Headset", transport: .usb, outputChannels: 2, inputChannels: 1,
        sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
    )
    static let mic = DeviceInfo(
        uid: "mic", name: "Mic", transport: .usb, outputChannels: 0, inputChannels: 1,
        sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: true, isAlive: true
    )

    struct LevelCall: Equatable { let level: Float; let uid: DeviceUID; let scope: VolumeScope }
    struct MuteCall: Equatable { let muted: Bool; let uid: DeviceUID; let scope: VolumeScope }

    private let lock = NSLock()
    private var devices = [builtIn, dell, mic]
    private var defaultOutput: DeviceUID?
    private var defaultInput: DeviceUID? = "mic"
    private var levels: [String: Float] = [:]
    private var mutes: [String: Bool] = [:]
    private var otherAudio: Set<DeviceUID> = []
    private var processes: [AudioProcess] = []
    private var snapshots = 0
    private var levelLog: [LevelCall] = []
    private var muteLog: [MuteCall] = []
    private var continuation: AsyncStream<HALEvent>.Continuation?

    init(defaultOutput: DeviceUID? = "builtin") {
        self.defaultOutput = defaultOutput
    }

    var snapshotCount: Int { lock.withLock { snapshots } }
    var levelCalls: [LevelCall] { lock.withLock { levelLog } }
    var muteCalls: [MuteCall] { lock.withLock { muteLog } }
    var currentDefaultOutput: DeviceUID? { lock.withLock { defaultOutput } }

    /// Something outside the app changed the default output.
    func simulateDefaultOutput(_ uid: DeviceUID?) { lock.withLock { defaultOutput = uid } }
    /// Another app is playing to every output, or to none.
    func simulateOtherAudio(_ running: Bool) { lock.withLock { otherAudio = running ? ["builtin", "dell", "headset"] : [] } }
    func simulateOtherAudio(on devices: Set<DeviceUID>) { lock.withLock { otherAudio = devices } }
    func simulateDevices(_ list: [DeviceInfo]) { lock.withLock { devices = list } }
    /// The processes that have audio open. A device counts as carrying other
    /// audio when one of them plays to it.
    func simulateProcesses(_ list: [AudioProcess]) { lock.withLock { processes = list } }
    func send(_ event: HALEvent) { lock.withLock { continuation }?.yield(event) }

    /// How often only the volumes were read.
    var levelReadCount: Int { lock.withLock { levelReads } }
    private var levelReads = 0
    /// From now on, every look at the system fails, or no longer does.
    func simulateFailingLooks(_ failing: Bool) { lock.withLock { looksFail = failing } }
    private var looksFail = false
    /// Runs each time the default device is set, before it takes effect.
    func whenDefaultIsSet(_ action: (@Sendable () -> Void)?) { lock.withLock { onSetDefault = action } }
    private var onSetDefault: (@Sendable () -> Void)?
    /// The system takes its time: a chosen output is not in use yet.
    func simulateSlowSwitching(_ slow: Bool) { lock.withLock { switchesSlowly = slow } }
    private var switchesSlowly = false

    func levels(in snapshot: HALSnapshot, outputs: Set<DeviceUID>) -> HALSnapshot {
        lock.withLock {
            levelReads += 1
            var result = snapshot
            for device in result.devices where device.hasHardwareOutputVolume && outputs.contains(device.uid) {
                let volume = HardwareVolume(
                    level: levels["output:\(device.uid)"] ?? 0.5, muted: mutes["output:\(device.uid)"] ?? false
                )
                result.hardwareOutputs[device.uid] = volume
                if device.uid == result.defaultOutput {
                    result.hardwareOutputLevel = volume.level
                    result.hardwareOutputMuted = volume.muted
                }
            }
            if let device = result.device(result.defaultInput), device.hasHardwareInputVolume {
                result.hardwareInputLevel = levels["input:\(device.uid)"] ?? 0.5
                result.hardwareInputMuted = mutes["input:\(device.uid)"] ?? false
            }
            return result
        }
    }

    func snapshot() throws -> HALSnapshot {
        try lock.withLock {
            snapshots += 1
            if looksFail { throw HALError(operation: "fake look", status: -1) }
            var result = HALSnapshot(devices: devices + (shown ?? published).map(\.asDevice), defaultOutput: defaultOutput, defaultInput: defaultInput, systemOutput: "builtin")
            if let device = result.device(defaultOutput), device.hasHardwareOutputVolume {
                result.hardwareOutputLevel = levels["output:\(device.uid)"] ?? 0.5
                result.hardwareOutputMuted = mutes["output:\(device.uid)"] ?? false
            }
            for device in devices where device.hasHardwareOutputVolume {
                result.hardwareOutputs[device.uid] = HardwareVolume(
                    level: levels["output:\(device.uid)"] ?? 0.5, muted: mutes["output:\(device.uid)"] ?? false
                )
            }
            if let device = result.device(defaultInput), device.hasHardwareInputVolume {
                result.hardwareInputLevel = levels["input:\(device.uid)"] ?? 0.5
                result.hardwareInputMuted = mutes["input:\(device.uid)"] ?? false
            }
            // "Another app is playing" is, as on the real system, a process
            // that plays: one with no identity, so it is nobody's row.
            result.processes = processes
            result.driver = driver
            result.publishedDevices = published
            if !otherAudio.isEmpty {
                result.processes.append(AudioProcess(
                    pid: 9_999, bundleID: "", name: "", isApp: false, isPlaying: true,
                    outputDevices: otherAudio, owner: nil
                ))
            }
            result.devicesWithOtherOutput = result.processes
                .filter(\.isPlaying)
                .reduce(into: []) { $0.formUnion($1.outputDevices) }
            return result
        }
    }

    struct DefaultDeviceCall: Equatable { let uid: DeviceUID; let role: DeviceRole }
    var defaultDeviceCalls: [DefaultDeviceCall] { lock.withLock { recordedDefaultCalls } }
    private var recordedDefaultCalls: [DefaultDeviceCall] = []

    func setDefaultDevice(_ uid: DeviceUID, role: DeviceRole) throws {
        lock.withLock { onSetDefault }?()
        try lock.withLock {
            recordedDefaultCalls.append(DefaultDeviceCall(uid: uid, role: role))
            guard devices.contains(where: { $0.uid == uid }) else { throw HALError(operation: "unknown device", status: -1) }
            switch role {
            case .output: if !switchesSlowly { defaultOutput = uid }
            case .input: defaultInput = uid
            case .systemOutput: break
            }
        }
    }

    func setHardwareLevel(_ level: Float, deviceUID: DeviceUID, scope: VolumeScope) throws {
        lock.withLock {
            levelLog.append(LevelCall(level: level, uid: deviceUID, scope: scope))
            levels["\(scope == .output ? "output" : "input"):\(deviceUID)"] = level
        }
    }

    struct RateCall: Equatable { let rate: Double; let uid: DeviceUID }
    var rateCalls: [RateCall] { lock.withLock { rateLog } }
    private var rateLog: [RateCall] = []

    func setSampleRate(_ rate: Double, deviceUID: DeviceUID) throws {
        lock.withLock {
            rateLog.append(RateCall(rate: rate, uid: deviceUID))
            devices = devices.map { $0.uid == deviceUID ? $0.at(rate) : $0 }
        }
    }

    /// Devices with a volume and no mute switch.
    func simulateNoMute(_ uids: Set<DeviceUID>) { lock.withLock { withoutMute = uids } }
    private var withoutMute: Set<DeviceUID> = []

    func setHardwareMuted(_ muted: Bool, deviceUID: DeviceUID, scope: VolumeScope) throws {
        try lock.withLock {
            guard !withoutMute.contains(deviceUID) else { throw HALError(operation: "no mute", status: -1) }
            muteLog.append(MuteCall(muted: muted, uid: deviceUID, scope: scope))
            mutes["\(scope == .output ? "output" : "input"):\(deviceUID)"] = muted
        }
    }

    /// The audio driver: with one that is ready, a device that is published
    /// is there at the next look.
    func simulateDriver(_ state: DriverState, devices: [PublishedDevice] = []) {
        lock.withLock { driver = state; published = devices }
    }
    var publishCalls: [[PublishedDevice]] { lock.withLock { publishLog } }
    private var publishLog: [[PublishedDevice]] = []
    private var driver = DriverState.missing
    private var published: [PublishedDevice] = []

    func publish(_ devices: [PublishedDevice]) throws {
        lock.withLock { onPublish }?(devices)
        try lock.withLock {
            publishLog.append(devices)
            guard driver == .ready else { throw HALError(operation: "no driver", status: -1) }
            published = devices
        }
    }

    /// Runs each time the driver is told, before it is.
    func whenPublishing(_ action: (@Sendable ([PublishedDevice]) -> Void)?) { lock.withLock { onPublish = action } }
    private var onPublish: (@Sendable ([PublishedDevice]) -> Void)?

    /// The driver takes the list at once and changes its devices later: the
    /// system goes on showing them as they are now (or as `showing` says,
    /// halfway there) until `catchUp`.
    func simulateLaggingDriver(showing devices: [PublishedDevice]? = nil) {
        lock.withLock { shown = devices ?? published }
    }
    func catchUp() { lock.withLock { shown = nil } }
    private var shown: [PublishedDevice]?

    /// Somebody does audio on the device for this many more checks; nil:
    /// for as long as anyone asks.
    func simulateRunning(_ uid: DeviceUID, forChecks checks: Int?) {
        lock.withLock { running[uid] = checks ?? .max }
    }
    private var running: [DeviceUID: Int] = [:]
    /// Every check of whether a device is running, in order.
    var runningChecks: [DeviceUID] { lock.withLock { runningLog } }
    private var runningLog: [DeviceUID] = []

    func isRunningSomewhere(_ uid: DeviceUID) -> Bool {
        lock.withLock {
            runningLog.append(uid)
            guard let left = running[uid], left > 0 else { return false }
            running[uid] = left == .max ? left : left - 1
            return true
        }
    }

    func events() -> AsyncStream<HALEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: HALEvent.self)
        lock.withLock { self.continuation = continuation }
        return stream
    }
}

extension PublishedDevice {
    /// As the audio system shows it.
    var asDevice: DeviceInfo {
        DeviceInfo(
            uid: uid, name: name, transport: .virtual, outputChannels: channels, inputChannels: channels,
            sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: true
        )
    }
}

/// Polls until `condition` holds or the timeout passes.
func eventually(timeout: Duration = .seconds(2), _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Stands in for the real permission probe, which plays and captures audio.
final class FakeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: CapturePermission? = .granted
    private var runs = 0
    private var rechecks = 0
    private var hangs = false

    var result: CapturePermission? {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }

    /// When set, a probe never answers: the prompt nobody clicks.
    var neverAnswers: Bool {
        get { lock.withLock { hangs } }
        set { lock.withLock { hangs = newValue } }
    }

    var count: Int { lock.withLock { runs } }
    /// How many of the runs kept this app's own output audible.
    var recheckCount: Int { lock.withLock { rechecks } }

    func run(_ keepOwnOutputAudible: Bool) async -> CapturePermission? {
        let (result, hang) = lock.withLock { () -> (CapturePermission?, Bool) in
            runs += 1
            if keepOwnOutputAudible { rechecks += 1 }
            return (answer, hangs)
        }
        if hang { try? await Task.sleep(for: .seconds(3600)) }
        return result
    }
}

extension DeviceInfo {
    /// The same device working at another rate.
    func at(_ rate: Double, offering rates: [Double]? = nil) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: name, transport: transport, outputChannels: outputChannels, inputChannels: inputChannels,
            sampleRate: rate, hasHardwareOutputVolume: hasHardwareOutputVolume,
            hasHardwareInputVolume: hasHardwareInputVolume, isAlive: isAlive, sampleRates: rates ?? sampleRates
        )
    }
}
