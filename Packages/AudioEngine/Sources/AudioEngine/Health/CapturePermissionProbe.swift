import AVFoundation
import CoreAudio
import Foundation

/// Finds out whether this app may capture audio, without waiting for some
/// other app to play something.
///
/// macOS has no call that answers the question. A tap that was refused starts
/// and runs like any other and simply delivers silence (spike 13). So the
/// probe plays a signal of its own, far too quiet to hear, taps only its own
/// process, and looks at what arrives: the signal means allowed, silence
/// while it is provably playing means refused.
///
/// Starting the tap is also what makes the system show its prompt the first
/// time; the start waits for as long as the prompt is on screen.
public enum CapturePermissionProbe {
    /// Enough audio cycles to be sure silence is an answer and not a slow start.
    static let minimumCallbacks: UInt64 = 10
    /// −72 dBFS: eight steps of a 16-bit sample.
    static let signalAmplitude: Int16 = 8

    struct Measurement: Sendable {
        var callbacks: UInt64
        var inputPeak: Float
        var secondsToStart: Double
    }

    static func verdict(callbacks: UInt64, inputPeak: Float) -> CapturePermission? {
        if inputPeak.isFinite, inputPeak > 0 { return .granted }
        if inputPeak == 0, callbacks >= minimumCallbacks { return .denied }
        return nil
    }

    /// The output the probe's private aggregate is built on: the default one,
    /// unless it also has inputs (which would join the aggregate).
    static func device(in snapshot: HALSnapshot) -> DeviceInfo? {
        func usable(_ device: DeviceInfo) -> Bool {
            device.isAlive && device.outputChannels > 0 && device.inputChannels == 0
                && device.sampleRate.isFinite && device.sampleRate >= 1
        }
        if let preferred = snapshot.device(snapshot.defaultOutput), usable(preferred) { return preferred }
        return snapshot.devices.first(where: usable)
    }

    /// `nil` when the probe could not tell (no usable output device, say).
    ///
    /// `keepOwnOutputAudible`: pass true while a session is running. The
    /// probe then does not mute this process, which would silence what the
    /// session is playing; the price is that the −72 dBFS tone is not muted
    /// either.
    public static func run(keepOwnOutputAudible: Bool = false) async -> CapturePermission? {
        guard let measurement = await measure(keepOwnOutputAudible: keepOwnOutputAudible) else { return nil }
        return verdict(callbacks: measurement.callbacks, inputPeak: measurement.inputPeak)
    }

    static func measure(keepOwnOutputAudible: Bool = false) async -> Measurement? {
        guard let snapshot = try? SystemHAL().snapshot(),
              let device = device(in: snapshot),
              let own = AudioObject.processObject(forPID: getpid()) else { return nil }

        let tap = CATapDescription(stereoMixdownOfProcesses: [own])
        tap.muteBehavior = keepOwnOutputAudible ? .unmuted : .mutedWhenTapped
        guard let io = try? TapIO(
            tap: tap, name: SessionNaming.prefix + "permission-probe",
            outputDeviceUID: device.uid, sampleRate: device.sampleRate
        ) else { return nil }
        defer { io.stop() }
        io.setGain(0)
        let began = Date()
        guard (try? io.start()) != nil else { return nil }
        let secondsToStart = Date().timeIntervalSince(began)

        // Played only once the tap is in place, so the signal is muted on its
        // way to the speakers as well as being far below audibility.
        guard let player = try? AVAudioPlayer(data: signalFile()) else { return nil }
        player.numberOfLoops = -1
        guard player.play() else { return nil }
        defer { player.stop() }

        var measurement = Measurement(callbacks: 0, inputPeak: 0, secondsToStart: secondsToStart)
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            let stats = io.stats()
            measurement.callbacks = stats.callbacks
            measurement.inputPeak = max(measurement.inputPeak, stats.input_peak)
            if verdict(callbacks: measurement.callbacks, inputPeak: measurement.inputPeak) == .granted { break }
        }
        return measurement
    }

    /// Half a second of a 220 Hz sine as a 16-bit mono WAV file in memory.
    static func signalFile(sampleRate: Int = 48_000) -> Data {
        let frames = sampleRate / 2
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + frames * 2))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(frames * 2))
        for frame in 0..<frames {
            let phase = 2 * Double.pi * 220 * Double(frame) / Double(sampleRate)
            append(Int16((sin(phase) * Double(signalAmplitude)).rounded()))
        }
        return data
    }

    #if DEBUG
    /// Development builds only: the raw numbers behind the verdict.
    public static func report() async -> [String: String] {
        guard let measurement = await measure() else { return ["result": "inconclusive (could not measure)"] }
        let result = verdict(callbacks: measurement.callbacks, inputPeak: measurement.inputPeak)
        return [
            "result": result.map { "\($0)" } ?? "inconclusive",
            "callbacks": "\(measurement.callbacks)",
            "inputPeak": "\(measurement.inputPeak)",
            "secondsToStart": String(format: "%.2f", measurement.secondsToStart),
        ]
    }
    #endif
}
