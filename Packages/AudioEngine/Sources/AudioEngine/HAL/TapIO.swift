import AudioCore
import CoreAudio
import Foundation

public enum SessionError: Error, Equatable, Sendable {
    case deviceNotFound(DeviceUID)
    /// Not interleaved Float32, or no output stream.
    case unsupportedFormat(String)
    case permissionDenied
    case hal(HALError)
}

/// One tap + one private aggregate device + one IOProc driving one `sc_strip`.
///
/// The aggregate's clock is the real output device, so the IOProc runs on that
/// device's IO thread: it reads the tapped audio as input and writes the
/// processed audio to the device as output. The render code is the C function
/// `sc_strip_ioproc`; nothing in Swift runs on the audio thread.
final class TapIO: @unchecked Sendable {
    private let lock = NSLock()
    private var strip: OpaquePointer?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var running = false
    private var gain: Float = 1

    init(tap: CATapDescription, name: String, outputDeviceUID: DeviceUID, sampleRate: Double) throws {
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
                uid: "\(name).\(UUID().uuidString)", name: name, outputDeviceUID: outputDeviceUID, tapUUID: tap.uuid
            )
            try Self.check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID), "create aggregate")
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

    /// The dictionary the M0 spike validated on macOS 27.
    static func aggregateDescription(
        uid: String, name: String, outputDeviceUID: DeviceUID, tapUUID: UUID
    ) -> [String: Any] {
        [
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUUID.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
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

    /// After the audio service restarted, the IDs held here are stale and
    /// may name another app's objects: forget them without calling the HAL.
    /// The strip is deliberately not freed, in case an IO thread of the old
    /// connection is still unwinding; that is a few hundred bytes per restart.
    func abandon() {
        lock.lock()
        defer { lock.unlock() }
        running = false
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        strip = nil
    }

    func setGain(_ gain: Float) {
        lock.lock()
        defer { lock.unlock() }
        self.gain = gain
        if let strip, running { sc_strip_set_gain(strip, gain) }
    }

    /// Peaks reset on every read: one reader only.
    func stats() -> sc_strip_stats {
        lock.lock()
        defer { lock.unlock() }
        var stats = sc_strip_stats()
        if let strip { sc_strip_read_stats(strip, &stats) }
        return stats
    }

    /// Immediate, ordered teardown; safe to call twice. Fade out before this.
    /// The strip is freed last: AudioDeviceStop does not return while a cycle
    /// is still in the IOProc.
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                if running { AudioDeviceStop(aggregateID, ioProcID) }
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        if let strip { sc_strip_destroy(strip) }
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
