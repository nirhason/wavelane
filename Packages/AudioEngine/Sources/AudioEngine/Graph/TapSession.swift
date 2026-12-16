import CoreAudio
import Foundation

/// A session on the real audio system. Every kind is one tap read by
/// one IOProc; they differ in what is tapped and whether it is muted:
///
/// - an output's software volume taps everything playing to the device,
///   except this app and the apps that have a strip of their own, muted;
/// - an app's strip taps that app's processes, muted, and re-renders them;
/// - a meter session taps an app's processes without muting and renders nothing;
/// - an app's copy and a mirror tap what the strip and the output's session
///   tap, without muting, and render it on another output;
/// - a feed taps an app, or reads an input device, and renders it into a
///   virtual device through a matrix of connections;
/// - a monitor reads a virtual device and renders it on an output.
public final class TapSession: RunningSession, @unchecked Sendable {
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

    public func setTone(_ tone: Tone) {
        lock.lock()
        current.tone = tone
        lock.unlock()
        io.setTone(tone)
    }

    public func setOutputTone(_ tone: Tone) {
        lock.lock()
        current.outputTone = tone
        lock.unlock()
        io.setOutputTone(tone)
    }

    public func setCorrection(_ correction: HeadphoneCorrection?) {
        lock.lock()
        current.correction = correction
        lock.unlock()
        io.setCorrection(correction)
    }

    public func setRoutes(_ routes: [UInt64]) {
        lock.lock()
        current.routing?.routes = routes
        lock.unlock()
        io.setRoutes(routes)
    }

    /// Edits the running tap's process list (spike 8: no gap in the audio).
    /// A process that has exited since the list was made is left out.
    ///
    /// The session's spec changes only once the system has taken the new
    /// list; until then it still shows the old one, and whoever compares it
    /// with what is wanted will ask again.
    public func setProcesses(_ processes: [Int32]) {
        guard let own = AudioObject.processObject(forPID: getpid()) else { return }
        let objects = processes.compactMap { AudioObject.processObject(forPID: $0) }
        guard io.setProcesses(SystemSessionBuilder.tapProcesses(for: spec.kind, own: own, objects: objects)) else { return }
        lock.lock()
        current.processes = processes
        lock.unlock()
    }

    public func health() -> SessionHealth {
        let stats = io.stats()
        return SessionHealth(
            callbacks: stats.callbacks, inputPeak: stats.input_peak, nanGuardHits: stats.nan_guard_hits,
            limiterReduction: stats.limiter_reduction, gaps: io.gaps()
        )
    }

    /// What is heard: after the gain for a session that renders, and what
    /// the app is putting out for one that only listens.
    public func meter() -> MeterLevel {
        let meter = io.meter()
        if spec.kind == .meter { return MeterLevel(peak: meter.input_peak) }
        return MeterLevel(peak: meter.output_peak, limiterReduction: meter.limiter_reduction)
    }

    public func stop() async {
        io.setGain(0)
        try? await Task.sleep(for: .milliseconds(20))
        io.stop()
    }

    public var isStale: Bool { io.isStale }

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
        guard let own = AudioObject.processObject(forPID: getpid()) else {
            throw SessionError.hal(HALError(operation: "find own process object", status: -1))
        }
        let objects = spec.processes.compactMap { AudioObject.processObject(forPID: $0) }
        let processes = Self.tapProcesses(for: spec.kind, own: own, objects: objects)

        let tap: CATapDescription?
        switch spec.kind {
        case .deviceVolume:
            tap = CATapDescription(excludingProcesses: processes, deviceUID: spec.deviceUID, stream: 0)
            tap?.muteBehavior = .mutedWhenTapped
        case .app:
            // Every process of the app has gone since the plan was made.
            guard !processes.isEmpty else { throw SessionError.noProcesses }
            tap = CATapDescription(stereoMixdownOfProcesses: processes)
            tap?.muteBehavior = .mutedWhenTapped
        case .mirror:
            guard let source = spec.sourceUID else { throw SessionError.deviceNotFound("") }
            tap = CATapDescription(excludingProcesses: processes, deviceUID: source, stream: 0)
            tap?.muteBehavior = .unmuted
        case .meter, .appCopy:
            guard !processes.isEmpty else { throw SessionError.noProcesses }
            tap = CATapDescription(stereoMixdownOfProcesses: processes)
            tap?.muteBehavior = .unmuted
        case .feed, .monitor:
            guard let routing = spec.routing else { throw SessionError.unsupportedFormat("a routed session without routes") }
            if let input = routing.inputUID {
                guard AudioObject.device(forUID: input) != nil else { throw SessionError.deviceNotFound(input) }
                tap = nil
            } else {
                guard !processes.isEmpty else { throw SessionError.noProcesses }
                tap = CATapDescription(stereoMixdownOfProcesses: processes)
                tap?.muteBehavior = routing.mutes ? .mutedWhenTapped : .unmuted
            }
        }

        let io = try TapIO(
            tap: tap, name: SessionNaming.prefix + spec.identity,
            // A session that only listens opens no output device.
            outputDeviceUID: spec.kind == .meter ? nil : spec.deviceUID,
            inputDeviceUID: spec.routing?.inputUID, sampleRate: spec.sampleRate, routes: spec.routing?.routes
        )
        io.setGain(spec.gain)
        io.setTone(spec.tone)
        io.setOutputTone(spec.outputTone)
        io.setCorrection(spec.correction)
        do {
            try io.start()
        } catch {
            io.stop()
            throw error
        }
        return TapSession(spec: spec, io: io)
    }

    /// The process objects a tap of this kind is given.
    ///
    /// An output's tap, or a mirror's, lists what it leaves out, and our own process is
    /// always among them: tapped, we would capture and mute what we render.
    /// For the same reason an app's tap never holds our own process.
    static func tapProcesses(
        for kind: SessionSpec.Kind, own: AudioObjectID, objects: [AudioObjectID]
    ) -> [AudioObjectID] {
        let others = objects.filter { $0 != own }
        return kind == .deviceVolume || kind == .mirror ? [own] + others : others
    }
}
