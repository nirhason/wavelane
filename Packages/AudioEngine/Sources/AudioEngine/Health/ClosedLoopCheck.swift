// Development builds only: this starts audio capture from a command-line
// flag, which a shipped app must never offer.
#if DEBUG
import CoreAudio
import Foundation

public struct ClosedLoopResult: Codable, Sendable {
    public var callbacks: UInt64
    public var measuredPeak: Float
    public var nanGuardHits: UInt32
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
        guard let tone = AudioObject.processObject(forPID: tonePID) else {
            throw SessionError.hal(HALError(operation: "find the tone process \(tonePID)", status: -1))
        }

        let spec = SessionSpec(kind: .deviceVolume, deviceUID: device.uid, sampleRate: device.sampleRate, gain: 0.5)
        let session = try await SystemSessionBuilder().makeSession(spec)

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
            throw error
        }

        try? await Task.sleep(for: .seconds(seconds))
        let stats = meter.stats()
        meter.stop()
        await session.stop()
        return ClosedLoopResult(callbacks: stats.callbacks, measuredPeak: stats.input_peak, nanGuardHits: stats.nan_guard_hits)
    }
}
#endif
