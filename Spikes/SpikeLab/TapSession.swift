// Throwaway spike code: one process tap + private aggregate + IOProc.
// The IOProc is a Swift block here ONLY because this is a measurement spike;
// production render code lives in AudioCore (C++).
import CoreAudio
import Foundation

/// Streaming single-bin DFT, to tell two test tones apart in one signal.
struct Goertzel {
    let coefficient: Double
    var s1 = 0.0, s2 = 0.0, count = 0.0
    init(frequency: Double, sampleRate: Double) {
        coefficient = 2.0 * cos(2.0 * Double.pi * frequency / sampleRate)
    }
    mutating func push(_ x: Float) {
        let s0 = Double(x) + coefficient * s1 - s2
        s2 = s1; s1 = s0; count += 1
    }
    /// Estimated peak amplitude of the tone at this frequency.
    var amplitude: Double {
        guard count > 0 else { return 0 }
        let power = s1 * s1 + s2 * s2 - coefficient * s1 * s2
        return 2.0 * power.squareRoot() / count
    }
}

final class TapStats {
    var callbacks = 0
    var frames = 0
    var sumSquares = 0.0
    var peak: Float = 0
    var startHost: UInt64 = 0
    var firstCallbackHost: UInt64 = 0
    var firstNonZeroHost: UInt64 = 0
    var lastCallbackHost: UInt64 = 0
    var maxCallbackGapHost: UInt64 = 0
    var inputChannels = 0
    var outputChannels = 0
    var bufferFrames = 0
    var toneA: Goertzel
    var toneB: Goertzel
    init(sampleRate: Double) {
        toneA = Goertzel(frequency: 440, sampleRate: sampleRate)
        toneB = Goertzel(frequency: 1000, sampleRate: sampleRate)
    }
}

final class TapSession {
    let label: String
    let description: CATapDescription
    private(set) var tapID = AudioObjectID(kAudioObjectUnknown)
    private(set) var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private(set) var stats: TapStats
    private(set) var sampleRate = 0.0
    private(set) var tapFormat = AudioStreamBasicDescription()
    var renderGain: Float

    init(
        label: String,
        description: CATapDescription,
        outputUID: String,
        renderGain: Float
    ) throws {
        self.label = label
        self.description = description
        self.renderGain = renderGain
        description.name = "sc-spike-\(label)"
        description.uuid = UUID()
        description.isPrivate = true

        try check(AudioHardwareCreateProcessTap(description, &tapID), "create tap \(label)")
        tapFormat = try getScalar(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription())

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "sc-spike-agg-\(label)",
            kAudioAggregateDeviceUIDKey: "sc-spike-agg-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try check(
            AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID),
            "create aggregate \(label)"
        )
        sampleRate = try getScalar(aggregateID, kAudioDevicePropertyNominalSampleRate, Float64(0))
        stats = TapStats(sampleRate: sampleRate > 0 ? sampleRate : tapFormat.mSampleRate)
    }

    func start() throws {
        let stats = self.stats
        let queue = DispatchQueue(label: "sc.spike.io.\(label)", qos: .userInteractive)
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) {
                [unowned self] _, inputData, _, outputData, _ in
                let now = mach_absolute_time()
                let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
                let output = UnsafeMutableAudioBufferListPointer(outputData)

                if stats.callbacks == 0 { stats.firstCallbackHost = now }
                if stats.lastCallbackHost != 0 {
                    stats.maxCallbackGapHost = max(stats.maxCallbackGapHost, now - stats.lastCallbackHost)
                }
                stats.lastCallbackHost = now
                stats.callbacks += 1

                // Measure the first input buffer (the tap).
                var inSamples: UnsafeMutablePointer<Float>?
                var inChannels = 0
                var inFrames = 0
                if let first = input.first, let data = first.mData, first.mNumberChannels > 0 {
                    inChannels = Int(first.mNumberChannels)
                    inFrames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * inChannels)
                    let samples = data.assumingMemoryBound(to: Float.self)
                    inSamples = samples
                    var localSum = 0.0
                    var localPeak: Float = 0
                    for frame in 0..<inFrames {
                        let x = samples[frame * inChannels]
                        localSum += Double(x) * Double(x)
                        localPeak = max(localPeak, abs(x))
                        stats.toneA.push(x)
                        stats.toneB.push(x)
                    }
                    stats.sumSquares += localSum
                    stats.frames += inFrames
                    stats.peak = max(stats.peak, localPeak)
                    if localPeak > 0, stats.firstNonZeroHost == 0 { stats.firstNonZeroHost = now }
                    stats.inputChannels = inChannels
                    stats.bufferFrames = inFrames
                }

                // Re-render the tap to the device output with a fixed gain.
                let gain = self.renderGain
                for buffer in output {
                    guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                    let outChannels = Int(buffer.mNumberChannels)
                    let outFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
                    let out = data.assumingMemoryBound(to: Float.self)
                    stats.outputChannels = outChannels
                    for frame in 0..<outFrames {
                        for channel in 0..<outChannels {
                            if let inSamples, frame < inFrames, gain != 0 {
                                out[frame * outChannels + channel] =
                                    inSamples[frame * inChannels + (channel % inChannels)] * gain
                            } else {
                                out[frame * outChannels + channel] = 0
                            }
                        }
                    }
                }
            },
            "create IOProc \(label)"
        )
        stats.startHost = mach_absolute_time()
        try check(AudioDeviceStart(aggregateID, ioProcID), "start \(label)")
    }

    /// Replace the tap's process list while IO is running.
    func setProcessesLive(_ processes: [AudioObjectID]) -> OSStatus {
        description.processes = processes
        var addr = address(kAudioTapPropertyDescription)
        var reference: CATapDescription = description
        return withUnsafePointer(to: &reference) { pointer in
            AudioObjectSetPropertyData(
                tapID, &addr, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), pointer
            )
        }
    }

    func stop() {
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    func report() -> [String: Any] {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func milliseconds(_ host: UInt64) -> Double {
            Double(host) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
        }
        let rms = stats.frames > 0 ? (stats.sumSquares / Double(stats.frames)).squareRoot() : 0
        return [
            "label": label,
            "callbacks": stats.callbacks,
            "frames": stats.frames,
            "rms": rms,
            "peak": Double(stats.peak),
            "tone440": stats.toneA.amplitude,
            "tone1000": stats.toneB.amplitude,
            "msToFirstCallback": stats.firstCallbackHost > 0
                ? milliseconds(stats.firstCallbackHost - stats.startHost) : -1,
            "msToFirstNonZero": stats.firstNonZeroHost > 0
                ? milliseconds(stats.firstNonZeroHost - stats.startHost) : -1,
            "maxCallbackGapMs": milliseconds(stats.maxCallbackGapHost),
            "bufferFrames": stats.bufferFrames,
            "inputChannels": stats.inputChannels,
            "outputChannels": stats.outputChannels,
            "aggregateSampleRate": sampleRate,
            "tapSampleRate": tapFormat.mSampleRate,
            "tapChannels": Int(tapFormat.mChannelsPerFrame),
            "tapInterleaved": tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
        ]
    }
}
