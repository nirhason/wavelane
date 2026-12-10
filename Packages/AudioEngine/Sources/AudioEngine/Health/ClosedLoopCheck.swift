// Development builds only: this starts audio capture from a command-line
// flag, which a shipped app must never offer.
#if DEBUG
import CoreAudio
import Foundation

public struct ClosedLoopResult: Codable, Sendable {
    /// What the measuring tap saw: only our own re-rendered audio.
    public var callbacks: UInt64
    public var measuredPeak: Float
    public var nanGuardHits: UInt32
    /// What the session itself captured from the tone.
    public var sessionCallbacks: UInt64
    public var sessionInputPeak: Float
    /// How long starting the session took. Seconds, not milliseconds, means
    /// the system's permission prompt was showing.
    public var secondsToStart: Double
}

/// Which part of the check failed, so the script can say something useful.
public struct ClosedLoopFailure: Error, CustomStringConvertible {
    public var stage: String
    public var underlying: String
    public var secondsToStart: Double
    public var description: String {
        "\(stage) failed after \(String(format: "%.1f", secondsToStart)) s: \(underlying)"
    }
}

/// End-to-end proof that the software-volume path works on this machine: it
/// halves a test tone through a real session and measures what comes out.
///
/// The measuring tap excludes the tone's own process, so the only tone it can
/// see is the one this app re-rendered.
public enum ClosedLoopCheck {
    public static func run(tonePID: pid_t, seconds: Double) async throws -> ClosedLoopResult {
        let snapshot = try SystemHAL().snapshot()
        guard let device = snapshot.device(snapshot.defaultOutput) else {
            throw SessionError.deviceNotFound(snapshot.defaultOutput ?? "default output")
        }

        let began = Date()
        let spec = SessionSpec(kind: .deviceVolume, deviceUID: device.uid, sampleRate: device.sampleRate, gain: 0.5)
        let session: any RunningSession
        do {
            session = try await SystemSessionBuilder().makeSession(spec)
        } catch {
            throw ClosedLoopFailure(
                stage: "starting the session", underlying: "\(error)", secondsToStart: Date().timeIntervalSince(began)
            )
        }
        let secondsToStart = Date().timeIntervalSince(began)

        // Looked up only now: if a permission prompt held the start up, the
        // tone may have ended meanwhile.
        guard let tone = AudioObject.processObject(forPID: tonePID) else {
            await session.stop()
            throw ClosedLoopFailure(
                stage: "finding the tone", underlying: "process \(tonePID) is not playing", secondsToStart: secondsToStart
            )
        }
        let tap = CATapDescription(excludingProcesses: [tone], deviceUID: device.uid, stream: 0)
        tap.muteBehavior = .unmuted
        let meter: TapIO
        do {
            meter = try TapIO(
                tap: tap, name: SessionNaming.prefix + "closed-loop-meter",
                outputDeviceUID: device.uid, sampleRate: device.sampleRate
            )
            meter.setGain(0)
            try meter.start()
        } catch {
            await session.stop()
            throw ClosedLoopFailure(stage: "starting the meter", underlying: "\(error)", secondsToStart: secondsToStart)
        }

        try? await Task.sleep(for: .seconds(seconds))
        let stats = meter.stats()
        let health = session.health()
        meter.stop()
        await session.stop()
        return ClosedLoopResult(
            callbacks: stats.callbacks, measuredPeak: stats.input_peak, nanGuardHits: stats.nan_guard_hits,
            sessionCallbacks: health.callbacks, sessionInputPeak: health.inputPeak, secondsToStart: secondsToStart
        )
    }
}
#endif
