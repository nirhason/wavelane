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

/// What a session reads: one tap, or the inputs of a device.
///
/// One of those + one private aggregate device + one IOProc driving one
/// `sc_strip`.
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
    private let description: CATapDescription?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    /// Made afresh for every aggregate, so it can name no other.
    private let aggregateUID: String
    private var ioProcID: AudioDeviceIOProcID?
    private var running = false
    private var gain: Float = 1
    /// How many input streams the aggregate has, and which are read.
    private var streams = 0
    private var own = 0..<0

    /// - tap: what is tapped; nil for a session that reads a device.
    /// - inputDeviceUID: the device whose inputs are read instead.
    /// - routes: the connections, for a session that has any. See
    ///   `setRoutes`.
    init(
        tap: CATapDescription?, name: String, outputDeviceUID: DeviceUID?, inputDeviceUID: DeviceUID? = nil,
        sampleRate: Double, routes: [UInt64]? = nil
    ) throws {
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

        tap?.name = name
        tap?.uuid = UUID()
        tap?.isPrivate = true

        do {
            var tapChannels = 0
            if let tap {
                try Self.check(AudioHardwareCreateProcessTap(tap, &tapID), "create tap")
                let tapFormat = try Self.wrap {
                    try AudioObject.get(tapID, AudioObject.address(kAudioTapPropertyFormat), default: AudioStreamBasicDescription())
                }
                guard Self.isInterleavedFloat32(tapFormat) else {
                    throw SessionError.unsupportedFormat("tap is not interleaved Float32")
                }
                tapChannels = Int(tapFormat.mChannelsPerFrame)
            }
            let description = Self.aggregateDescription(
                uid: aggregateUID, name: name, outputDeviceUID: outputDeviceUID, inputDeviceUID: inputDeviceUID, tapUUID: tap?.uuid
            )
            try Self.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), "create aggregate")
            // The audio callback is told which input streams are its own.
            // An output device that brings inputs of its own puts a
            // microphone ahead of them, to be played through the speakers
            // if they were mixed up: where the streams are not what they
            // should be, refuse to run rather than find out (spike 14).
            let layout = StreamLayout(
                ofOutput: outputDeviceUID.map(Self.inputStreamChannels) ?? [],
                ofInput: inputDeviceUID.map(Self.inputStreamChannels) ?? [], tap: tap == nil ? nil : tapChannels
            )
            streams = layout.channels.count
            own = layout.own
            let found = Self.settledInputStreams(of: aggregateID, expecting: layout.channels)
            guard layout.accepts(found) else {
                throw SessionError.unsupportedFormat("input streams of \(found) channels instead of \(layout.channels)")
            }
            guard let strip = sc_strip_create(sampleRate) else {
                throw SessionError.hal(HALError(operation: "create strip", status: -1))
            }
            self.strip = strip
            sc_strip_set_input_streams(strip, UInt32(own.lowerBound), UInt32(own.count))
            if let routes {
                guard sc_strip_use_matrix(strip) else {
                    throw SessionError.hal(HALError(operation: "create matrix", status: -1))
                }
                sc_strip_set_matrix(strip, routes, UInt32(routes.count))
            }
        } catch {
            stop()
            throw error
        }
    }

    deinit { stop() }

    /// With an output device, the dictionary the M0 spike validated on
    /// macOS 27. Without one, the tap alone.
    ///
    /// An input device joins after the output device, which stays the
    /// clock: its drift is made up for, as the tap's is.
    static func aggregateDescription(
        uid: String, name: String, outputDeviceUID: DeviceUID?, inputDeviceUID: DeviceUID? = nil, tapUUID: UUID?
    ) -> [String: Any] {
        var description: [String: Any] = [
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
        ]
        if let tapUUID {
            description[kAudioAggregateDeviceTapAutoStartKey] = true
            description[kAudioAggregateDeviceTapListKey] = [[
                kAudioSubTapUIDKey: tapUUID.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ] as [String: Any]]
        }
        if let outputDeviceUID {
            description[kAudioAggregateDeviceMainSubDeviceKey] = outputDeviceUID
            description[kAudioAggregateDeviceClockDeviceKey] = outputDeviceUID
            var members: [[String: Any]] = [[kAudioSubDeviceUIDKey: outputDeviceUID]]
            if let inputDeviceUID {
                members.append([kAudioSubDeviceUIDKey: inputDeviceUID, kAudioSubDeviceDriftCompensationKey: true])
            }
            description[kAudioAggregateDeviceSubDeviceListKey] = members
        }
        return description
    }

    /// The channels of each input stream of a device, in order.
    private static func inputStreamChannels(_ device: AudioObjectID) -> [Int] {
        let streams = (try? AudioObject.getArray(
            device, AudioObject.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
            of: AudioObjectID.self
        )) ?? []
        return streams.map { stream in
            let format = try? AudioObject.get(
                stream, AudioObject.address(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription()
            )
            return Int(format?.mChannelsPerFrame ?? 0)
        }
    }

    private static func inputStreamChannels(_ uid: DeviceUID) -> [Int] {
        AudioObject.device(forUID: uid).map(inputStreamChannels) ?? []
    }

    /// A new aggregate may take a moment to have all of its members.
    private static func settledInputStreams(of aggregate: AudioObjectID, expecting wanted: [Int]) -> [Int] {
        var found = inputStreamChannels(aggregate)
        for _ in 0..<25 where found.count < wanted.count && wanted.count > 1 {
            usleep(20_000)
            found = inputStreamChannels(aggregate)
        }
        return found
    }

    /// Streams that are somebody else's are not asked for: a microphone
    /// that happens to belong to the output device stays closed. Where the
    /// system does not take it they come along and are not read.
    private func closeOtherStreams() {
        guard streams > own.count, let ioProcID else { return }
        // AudioHardwareIOProcStreamUsage: the IOProc, a count, and that many
        // numbers.
        let header = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 12
        let size = header + streams * MemoryLayout<UInt32>.stride
        let usage = UnsafeMutableRawPointer.allocate(
            byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size),
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { usage.deallocate() }
        usage.storeBytes(of: unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        usage.storeBytes(of: UInt32(streams), toByteOffset: header - MemoryLayout<UInt32>.size, as: UInt32.self)
        for index in 0..<streams {
            usage.storeBytes(of: own.contains(index) ? 1 : 0, toByteOffset: header + index * 4, as: UInt32.self)
        }
        var address = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        let status = AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(size), usage)
        if status != noErr { Log.sessions.notice("could not close the streams that are not read: \(status)") }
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
        closeOtherStreams()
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

    /// The connections, of a session that was made with any: for each output
    /// channel the input channels that go to it. Taken over 10 ms.
    func setRoutes(_ routes: [UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        if let strip { sc_strip_set_matrix(strip, routes, UInt32(routes.count)) }
    }

    /// Replaces the running tap's process list: the processes tapped, or for
    /// a tap on a whole device the processes left out. IO keeps running.
    /// False when the system did not take the change.
    @discardableResult
    func setProcesses(_ processes: [AudioObjectID]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let description, tapID != kAudioObjectUnknown, !isStale else { return false }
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

/// Which input streams an aggregate of ours should have, and which of them
/// the session reads. Pure.
///
/// The output device's own inputs come first, the input device's after them,
/// the tap last: the members in the order they are listed, and taps after
/// devices (spike 14).
struct StreamLayout: Equatable {
    /// The channels of each stream.
    let channels: [Int]
    let own: Range<Int>

    init(ofOutput: [Int], ofInput: [Int], tap: Int?) {
        channels = ofOutput + ofInput + (tap.map { [$0] } ?? [])
        own = tap == nil
            ? ofOutput.count..<ofOutput.count + ofInput.count
            : channels.count - 1..<channels.count
    }

    /// With nothing but the tap there is nothing to mix up, and a device
    /// that does not list its stream yet may start all the same.
    func accepts(_ found: [Int]) -> Bool {
        guard !own.isEmpty else { return false }
        return channels.count == 1 ? found.count <= 1 : found == channels
    }
}
