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

final class FakeSession: RunningSession, @unchecked Sendable {
    private let lock = NSLock()
    private var current: SessionSpec
    private var gains: [Float] = []
    private var stops = 0
    private var fakeCallbacks: UInt64 = 0
    private var fakePeak: Float = 0

    init(spec: SessionSpec) { current = spec }

    var spec: SessionSpec { lock.withLock { current } }
    var setGainCalls: [Float] { lock.withLock { gains } }
    var stopCount: Int { lock.withLock { stops } }

    /// What the next `health()` reports.
    func report(callbacks: UInt64, inputPeak: Float) {
        lock.withLock { fakeCallbacks = callbacks; fakePeak = inputPeak }
    }

    func setGain(_ gain: Float) {
        lock.withLock { current.gain = gain; gains.append(gain) }
    }

    func health() -> SessionHealth {
        lock.withLock { SessionHealth(callbacks: fakeCallbacks, inputPeak: fakePeak, nanGuardHits: 0) }
    }

    func stop() async {
        lock.withLock { stops += 1 }
    }
}

final class FakeSessionBuilder: SessionBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeSession] = []
    private var attempts = 0
    private var error: (any Error)?

    /// Sessions built successfully, oldest first.
    var sessions: [FakeSession] { lock.withLock { made } }
    /// Every call to `makeSession`, including the ones that threw.
    var makeCount: Int { lock.withLock { attempts } }

    func failWith(_ error: (any Error)?) {
        lock.withLock { self.error = error }
    }

    func makeSession(_ spec: SessionSpec) async throws -> any RunningSession {
        try lock.withLock {
            attempts += 1
            if let error { throw error }
            let session = FakeSession(spec: spec)
            made.append(session)
            return session
        }
    }
}

func deviceVolumeSpec(_ uid: DeviceUID = "dell", rate: Double = 48_000, gain: Float = 0.5) -> SessionSpec {
    SessionSpec(kind: .deviceVolume, deviceUID: uid, sampleRate: rate, gain: gain)
}
