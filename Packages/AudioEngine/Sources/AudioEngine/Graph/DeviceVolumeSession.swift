import CoreAudio
import Foundation

/// Software volume for one output device: everything playing to it, except
/// this app, is muted at the tap and re-rendered through a gain.
public final class DeviceVolumeSession: RunningSession, @unchecked Sendable {
    private let io: TapIO
    private let lock = NSLock()
    private var current: SessionSpec

    init(spec: SessionSpec, io: TapIO) {
        current = spec
        self.io = io
    }

    public var spec: SessionSpec {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func setGain(_ gain: Float) {
        lock.lock()
        current.gain = gain
        lock.unlock()
        io.setGain(gain)
    }

    public func setProcesses(_ processes: [Int32]) {
        lock.lock()
        current.processes = processes
        lock.unlock()
    }

    public func health() -> SessionHealth {
        let stats = io.stats()
        return SessionHealth(
            callbacks: stats.callbacks, inputPeak: stats.input_peak, nanGuardHits: stats.nan_guard_hits,
            limiterReduction: stats.limiter_reduction
        )
    }

    public func meter() -> MeterLevel { .silent }

    public func stop() async {
        io.setGain(0)
        try? await Task.sleep(for: .milliseconds(20))
        io.stop()
    }

    public func abandon() {
        io.abandon()
    }
}

/// Builds real sessions on the Core Audio HAL.
public struct SystemSessionBuilder: SessionBuilding {
    public init() {}

    public func makeSession(_ spec: SessionSpec) async throws -> any RunningSession {
        guard AudioObject.device(forUID: spec.deviceUID) != nil else {
            throw SessionError.deviceNotFound(spec.deviceUID)
        }
        // Our own output must stay out of the tap, or we would capture and
        // mute what we render.
        guard let own = AudioObject.processObject(forPID: getpid()) else {
            throw SessionError.hal(HALError(operation: "find own process object", status: -1))
        }
        let tap = CATapDescription(excludingProcesses: [own], deviceUID: spec.deviceUID, stream: 0)
        tap.muteBehavior = .mutedWhenTapped

        let io = try TapIO(
            tap: tap, name: SessionNaming.prefix + spec.identity,
            outputDeviceUID: spec.deviceUID, sampleRate: spec.sampleRate
        )
        io.setGain(spec.gain)
        do {
            try io.start()
        } catch {
            io.stop()
            throw error
        }
        return DeviceVolumeSession(spec: spec, io: io)
    }
}
