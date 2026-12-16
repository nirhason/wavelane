import AudioCore
import CoreAudio
import Foundation

public enum SessionError: Error, Equatable, Sendable {
    case deviceNotFound(DeviceUID)
    /// Not interleaved Float32, or no output stream.
    case unsupportedFormat(String)
    case permissionDenied
    /// None of the app's processes is running any more.
    case noProcesses
    case hal(HALError)
}

/// One tap + one private aggregate device + one IOProc driving one `sc_strip`.
///
/// The aggregate's clock is the real output device, so the IOProc runs on that
/// device's IO thread: it reads the tapped audio as input and writes the
/// processed audio to the device as output. The render code is the C function
/// `sc_strip_ioproc`; nothing in Swift runs on the audio thread.
///
/// With no output device the aggregate holds the tap alone: the IOProc is
/// given no output and the strip only counts and meters what comes in.
/// (Written 2026-12-16 from the documented shape; not yet run on a real
/// system, see spike 17.)
final class TapIO: @unchecked Sendable {
    private let lock = NSLock()
    /// Noted before the first object is made.
    private let epoch = ServiceEpoch.current
    private var strip: OpaquePointer?
    private let description: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    /// Made afresh for every aggregate, so it can name no other.
    private let aggregateUID: String
    private var ioProcID: AudioDeviceIOProcID?
    private var running = false
    private var gain: Float = 1

    init(tap: CATapDescription, name: String, outputDeviceUID: DeviceUID?, sampleRate: Double) throws {
        description = tap
        aggregateUID = "\(name).\(UUID().uuidString)"
        if let outputDeviceUID {
            guard let device = AudioObject.device(forUID: outputDeviceUID) else {
                throw SessionError.deviceNotFound(outputDeviceUID)
            }
            let streams = (try? AudioObject.getArray(
                device, AudioObject.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput),
                of: AudioObjectID.self
            )) ?? []
            guard let stream = streams.first else { throw SessionError.unsupportedFormat("no output stream") }
            let outputFormat = try Self.wrap {
                try AudioObject.get(
                    stream, AudioObject.address(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription()
                )
            }
            guard Self.isInterleavedFloat32(outputFormat) else {
                throw SessionError.unsupportedFormat("output stream is not interleaved Float32")
            }
        }

        tap.name = name
        tap.uuid = UUID()
        tap.isPrivate = true

        do {
            try Self.check(AudioHardwareCreateProcessTap(tap, &tapID), "create tap")
            let tapFormat = try Self.wrap {
                try AudioObject.get(tapID, AudioObject.address(kAudioTapPropertyFormat), default: AudioStreamBasicDescription())
            }
            guard Self.isInterleavedFloat32(tapFormat) else {
                throw SessionError.unsupportedFormat("tap is not interleaved Float32")
            }
            let description = Self.aggregateDescription(
                uid: aggregateUID, name: name, outputDeviceUID: outputDeviceUID, tapUUID: tap.uuid
            )
            try Self.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), "create aggregate")
            // The audio callback reads the first input stream and takes it
            // for the tap. An output device that brings inputs of its own
            // would put a microphone there, to be played through the
            // speakers: refuse to run rather than find out (spike 14).
            let inputStreams = (try? AudioObject.getArray(
                aggregateID, AudioObject.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
                of: AudioObjectID.self
            )) ?? []
            guard inputStreams.count <= 1 else {
                throw SessionError.unsupportedFormat("\(inputStreams.count) input streams where only the tap belongs")
            }
            guard let strip = sc_strip_create(sampleRate) else {
                throw SessionError.hal(HALError(operation: "create strip", status: -1))
            }
            self.strip = strip
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    /// With an output device, the dictionary the M0 spike validated on
    /// macOS 27. Without one, the tap alone.
    static func aggregateDescription(
        uid: String, name: String, outputDeviceUID: DeviceUID?, tapUUID: UUID
    ) -> [String: Any] {
        var description: [String: Any] = [
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUUID.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        if let outputDeviceUID {
            description[kAudioAggregateDeviceMainSubDeviceKey] = outputDeviceUID
            description[kAudioAggregateDeviceClockDeviceKey] = outputDeviceUID
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputDeviceUID]]
        }
        return description
    }

    static func isInterleavedFloat32(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
            && format.mChannelsPerFrame > 0
            && (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 || format.mChannelsPerFrame == 1)
    }

    /// Starts IO silent, then releases the gain, so the first audible cycle
    /// fades in.
    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let strip, !running else { return }
        sc_strip_reset_gain(strip, 0)
        try Self.check(
            AudioDeviceCreateIOProcID(aggregateID, sc_strip_ioproc, UnsafeMutableRawPointer(strip), &ioProcID),
            "create IOProc"
        )
        try Self.check(AudioDeviceStart(aggregateID, ioProcID), "start IO")
        running = true
        sc_strip_set_gain(strip, gain)
    }

    /// The audio service has restarted since this was made, so none of its
    /// IDs may be used any more.
    var isStale: Bool { epoch != ServiceEpoch.current }

    /// After the audio service restarted, the IDs held here are stale and
    /// may name another app's objects: forget them without calling the HAL.
    /// The strip is deliberately not freed, in case an IO thread of the old
    /// connection is still unwinding; that is a few hundred bytes per restart.
    ///
    /// Unless it turns out to be alive: built in the instant between the
    /// service coming back and the news of it, it looks stale and is not.
    /// Forgotten, it would go on muting and playing for good.
    func abandon() {
        lock.lock()
        defer { lock.unlock() }
        if aggregateID != kAudioObjectUnknown, AudioObject.device(forUID: aggregateUID) == aggregateID {
            return tearDown()
        }
        running = false
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        strip = nil
    }

    #if DEBUG
    /// Development builds only, for `AudioLab`'s "rest": stops IO and starts
    /// it again, so that it waits for the next sound instead of running
    /// through the silence. Not used by the engine: whether the first
    /// moment of that sound is let through untouched has to be heard first.
    func rest() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let strip, let ioProcID, running else { return }
        AudioDeviceStop(aggregateID, ioProcID)
        sc_strip_reset_gain(strip, 0)
        running = false
        try Self.check(AudioDeviceStart(aggregateID, ioProcID), "start IO again")
        running = true
        sc_strip_set_gain(strip, gain)
    }
    #endif

    func setGain(_ gain: Float) {
        lock.lock()
        defer { lock.unlock() }
        self.gain = gain
        if let strip, running { sc_strip_set_gain(strip, gain) }
    }

    /// The equaliser and balance. Before IO starts or while it runs: the
    /// strip takes a new setting over 10 ms.
    func setTone(_ tone: Tone) {
        lock.lock()
        defer { lock.unlock() }
        guard let strip else { return }
        let heard = tone.applied
        heard.bands.withUnsafeBufferPointer { bands in
            guard let base = bands.baseAddress, bands.count == Tone.bandCount else { return }
            sc_strip_set_eq(strip, base, heard.preamp)
        }
        sc_strip_set_balance(strip, heard.balance)
    }

    /// The same for the output the session plays to: a second equaliser
    /// and balance after the first.
    func setOutputTone(_ tone: Tone) {
        lock.lock()
        defer { lock.unlock() }
        guard let strip else { return }
        let heard = tone.applied
        heard.bands.withUnsafeBufferPointer { bands in
            guard let base = bands.baseAddress, bands.count == Tone.bandCount else { return }
            sc_strip_set_output_eq(strip, base, heard.preamp)
        }
        sc_strip_set_output_balance(strip, heard.balance)
    }

    /// What evens out the headphones on the session's output, after both
    /// equalisers; nil for nothing.
    func setCorrection(_ correction: HeadphoneCorrection?) {
        lock.lock()
        defer { lock.unlock() }
        guard let strip else { return }
        let filters = (correction?.filters ?? []).map(\.core)
        sc_strip_set_correction(strip, filters, UInt32(filters.count), correction?.preamp ?? 0)
    }

    /// Replaces the running tap's process list: the processes tapped, or for
    /// a tap on a whole device the processes left out. IO keeps running.
    /// False when the system did not take the change.
    @discardableResult
    func setProcesses(_ processes: [AudioObjectID]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard tapID != kAudioObjectUnknown, !isStale else { return false }
        description.processes = processes
        var address = AudioObject.address(kAudioTapPropertyDescription)
        var reference: CATapDescription = description
        let status = withUnsafePointer(to: &reference) { pointer in
            AudioObjectSetPropertyData(
                tapID, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), pointer
            )
        }
        if status != noErr {
            Log.sessions.error("could not change a tap's process list: \(status)")
        }
        return status == noErr
    }

    /// The meter's own peaks, reset on every read: one reader only, and not
    /// the reader of `stats()`. Safe from any thread; silent once stopped.
    /// Never waits: this is called on the main thread thirty times a second,
    /// and stopping a session holds the lock for as long as the system takes.
    func meter() -> sc_strip_meter {
        var meter = sc_strip_meter(input_peak: 0, output_peak: 0, limiter_reduction: 1)
        guard lock.try() else { return meter }
        defer { lock.unlock() }
        if let strip { sc_strip_read_meter(strip, &meter) }
        return meter
    }

    /// Peaks reset on every read: one reader only.
    func stats() -> sc_strip_stats {
        lock.lock()
        defer { lock.unlock() }
        var stats = sc_strip_stats()
        if let strip { sc_strip_read_stats(strip, &stats) }
        return stats
    }

    /// How often a cycle did not follow on from the one before.
    func gaps() -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        return strip.map { sc_strip_gaps($0) } ?? 0
    }

    /// Immediate, ordered teardown; safe to call twice. Fade out before this.
    /// The strip is freed last, and a second later: AudioDeviceStop should
    /// not return while a cycle is still in the IOProc, but a cycle that did
    /// outlive it would otherwise write into freed memory.
    func stop() {
        if isStale { return abandon() }
        lock.lock()
        defer { lock.unlock() }
        tearDown()
    }

    /// Only with the lock held.
    private func tearDown() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                if running { AudioDeviceStop(aggregateID, ioProcID) }
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        if let strip {
            nonisolated(unsafe) let spent = strip
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { sc_strip_destroy(spent) }
        }
        running = false
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        strip = nil
    }

    private static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw SessionError.hal(HALError(operation: operation, status: status)) }
    }

    private static func wrap<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as HALError { throw SessionError.hal(error) }
    }
}
