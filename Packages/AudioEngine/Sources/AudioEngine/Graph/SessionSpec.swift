/// Where the system stands on letting this app capture other apps' audio.
public enum CapturePermission: Sendable, Equatable {
    case notRequested, requesting, granted, denied
}

/// What one session should be. The planner produces these; the reconciler
/// makes the running sessions match them.
public struct SessionSpec: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// Software volume for a whole output device.
        case deviceVolume
        /// One app's own strip: its processes are muted at the tap and
        /// re-rendered through a gain.
        case app
        /// Listens to one app for its level meter. Mutes nothing, renders nothing.
        case meter
        /// An app's sound on a second output, at the same time. Its tap does
        /// not mute: the first output plays on whatever becomes of this one.
        case appCopy
        /// The same for everything that plays to the output in use, except
        /// the apps that have a copy of their own.
        case mirror
        /// One source of a virtual device, an app or an input, into that device.
        case feed
        /// A virtual device, listened to on an output.
        case monitor

        /// Whether it belongs to a virtual device, and not to the mixer.
        var isRouting: Bool { self == .feed || self == .monitor }
    }

    /// What sets a session of a virtual device apart.
    public struct Routing: Sendable, Equatable {
        /// The source, or for a monitor the device that is listened to.
        public let sourceID: String
        /// The input that is read; nil for an app, which is tapped.
        public let inputUID: DeviceUID?
        /// How many channels the virtual device has.
        public let deviceChannels: Int
        /// For each channel that is played, the channels that go to it: bit
        /// n for channel n. Applied live.
        public var routes: [UInt64]
        /// Whether the app is silenced where it plays by itself.
        public let mutes: Bool

        public init(sourceID: String, inputUID: DeviceUID?, deviceChannels: Int, routes: [UInt64], mutes: Bool) {
            self.sourceID = sourceID
            self.inputUID = inputUID
            self.deviceChannels = deviceChannels
            self.routes = routes
            self.mutes = mutes
        }
    }

    public let kind: Kind
    public let deviceUID: DeviceUID
    public let sampleRate: Double
    public var gain: Float
    /// The app's bundle identifier; nil for a device session.
    public let appID: String?
    /// For an app, its copy or a meter: the processes that are tapped. For a
    /// device or a mirror:
    /// the processes left out of its tap, because a strip of their own
    /// renders them. Ascending.
    public var processes: [Int32]
    /// The equaliser and balance, as they are heard. Applied live, like the gain.
    public var tone: Tone
    /// The equaliser and balance of the output the session plays to, after
    /// the app's own. Applied live. An output's own session has only this.
    public var outputTone: Tone

    /// The correction of the output the session plays to, for the headphones
    /// connected there. Only one that is heard. Applied live.
    public var correction: HeadphoneCorrection?

    /// For a mirror: the output whose sound it repeats. For a monitor: the
    /// virtual device that is listened to.
    public let sourceUID: DeviceUID?

    /// Whether it opens a device with an input of its own, for which macOS
    /// wants the microphone permission. A meter opens no output.
    var needsMicrophone: Bool {
        kind.isRouting || (kind != .meter && deviceUID.hasPrefix(VirtualDevice.uidPrefix))
    }

    /// For a feed and a monitor, and only for them.
    public var routing: Routing?

    /// Whether the session does audio on any of these devices: the one it
    /// plays to, the one it repeats, or the one it reads.
    func touches(_ uids: Set<DeviceUID>) -> Bool {
        uids.contains(deviceUID)
            || sourceUID.map(uids.contains) == true
            || routing?.inputUID.map(uids.contains) == true
    }

    public init(
        kind: Kind, deviceUID: DeviceUID, sampleRate: Double, gain: Float,
        appID: String? = nil, processes: [Int32] = [], tone: Tone = Tone(), outputTone: Tone = Tone(),
        correction: HeadphoneCorrection? = nil, sourceUID: DeviceUID? = nil, routing: Routing? = nil
    ) {
        self.routing = routing
        self.sourceUID = sourceUID
        self.correction = correction
        self.tone = tone
        self.outputTone = outputTone
        self.kind = kind
        self.deviceUID = deviceUID
        self.sampleRate = sampleRate
        self.gain = gain
        self.appID = appID
        self.processes = processes
    }

    /// Two specs with the same identity are the same session: a difference in
    /// anything else (gain, processes) is applied live. A different identity
    /// means tear down and rebuild, which is why the sample rate is part of it.
    public var identity: String {
        // Never trap on a rate a driver made up (NaN, infinity).
        let rate = Int(exactly: sampleRate.rounded()) ?? 0
        if let routing {
            let size = "\(routing.deviceChannels)ch\(routing.mutes ? "+mute" : "")"
            return "\(subject):\(size):\(rate)"
        }
        if let sourceUID { return "\(kind.rawValue):\(sourceUID)>\(deviceUID):\(rate)" }
        guard let appID else { return "\(kind.rawValue):\(deviceUID):\(rate)" }
        return "\(kind.rawValue):\(appID)@\(deviceUID):\(rate)"
    }

    /// What the session is about, whatever device or rate it runs at. A new
    /// spec with the subject of a running session replaces that session.
    var subject: String {
        if let routing { return "\(kind.rawValue):\(routing.sourceID)>\(deviceUID)" }
        return kind == .appCopy ? "\(kind.rawValue):\(appID ?? "")@\(deviceUID)" : "\(kind.rawValue):\(appID ?? deviceUID)"
    }
}

public struct SessionHealth: Sendable, Equatable {
    public var callbacks: UInt64
    public var inputPeak: Float
    public var nanGuardHits: UInt32
    /// Lowest limiter gain since the previous read; 1 when it never acted.
    public var limiterReduction: Float
    /// How often, since the session started, an audio cycle did not follow
    /// on from the one before by the device's clock.
    public var gaps: UInt32

    public init(
        callbacks: UInt64, inputPeak: Float, nanGuardHits: UInt32, limiterReduction: Float = 1, gaps: UInt32 = 0
    ) {
        self.callbacks = callbacks
        self.inputPeak = inputPeak
        self.nanGuardHits = nanGuardHits
        self.limiterReduction = limiterReduction
        self.gaps = gaps
    }
}

/// What a level meter draws for one session, since it was last read.
public struct MeterLevel: Sendable, Equatable {
    /// 0...1 and above: the loudest sample that reached the output, or, for a
    /// session that only listens, the loudest that came in.
    public var peak: Float
    /// Lowest limiter gain; below 1 means the boost was being held back.
    public var limiterReduction: Float

    public init(peak: Float, limiterReduction: Float = 1) {
        self.peak = peak
        self.limiterReduction = limiterReduction
    }

    public static let silent = MeterLevel(peak: 0)
}

public protocol RunningSession: Sendable {
    var spec: SessionSpec { get }
    func setGain(_ gain: Float)
    /// Changes the equaliser and balance of the running session.
    func setTone(_ tone: Tone)
    /// Changes the equaliser and balance of the session's output.
    func setOutputTone(_ tone: Tone)
    /// Changes the correction of the session's output.
    func setCorrection(_ correction: HeadphoneCorrection?)
    /// Changes the connections of a session of a virtual device.
    func setRoutes(_ routes: [UInt64])
    /// Replaces the spec's process list on the running session, without a rebuild.
    func setProcesses(_ processes: [Int32])
    func health() -> SessionHealth
    /// For the level meter. Kept apart from `health()`: each resets only its own peaks.
    func meter() -> MeterLevel
    /// Whether the audio service has restarted since the session was built:
    /// it is dead, and what it holds may now name something else.
    var isStale: Bool { get }
    /// Fades out over 20 ms, then tears down. A stale one is abandoned.
    func stop() async
    /// Forgets every Core Audio object without calling the audio system.
    func abandon()
}

public protocol SessionBuilding: Sendable {
    func makeSession(_ spec: SessionSpec) async throws -> any RunningSession
}
