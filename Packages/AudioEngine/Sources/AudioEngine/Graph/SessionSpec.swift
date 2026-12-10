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
    }

    public let kind: Kind
    public let deviceUID: DeviceUID
    public let sampleRate: Double
    public var gain: Float

    public init(kind: Kind, deviceUID: DeviceUID, sampleRate: Double, gain: Float) {
        self.kind = kind
        self.deviceUID = deviceUID
        self.sampleRate = sampleRate
        self.gain = gain
    }

    /// Two specs with the same identity are the same session: a difference in
    /// anything else (gain) is applied live. A different identity means tear
    /// down and rebuild, which is why the sample rate is part of it.
    public var identity: String {
        // Never trap on a rate a driver made up (NaN, infinity).
        "\(kind.rawValue):\(deviceUID):\(Int(exactly: sampleRate.rounded()) ?? 0)"
    }
}

public struct SessionHealth: Sendable, Equatable {
    public var callbacks: UInt64
    public var inputPeak: Float
    public var nanGuardHits: UInt32

    public init(callbacks: UInt64, inputPeak: Float, nanGuardHits: UInt32) {
        self.callbacks = callbacks
        self.inputPeak = inputPeak
        self.nanGuardHits = nanGuardHits
    }
}

public protocol RunningSession: Sendable {
    var spec: SessionSpec { get }
    func setGain(_ gain: Float)
    func health() -> SessionHealth
    /// Fades out over 20 ms, then tears down.
    func stop() async
    /// Forgets every Core Audio object without calling the audio system.
    func abandon()
}

public protocol SessionBuilding: Sendable {
    func makeSession(_ spec: SessionSpec) async throws -> any RunningSession
}
