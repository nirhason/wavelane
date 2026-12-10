@testable import AudioEngine
import Foundation
import Testing

/// What the probe concludes from what its tap delivered while this process
/// was playing a test signal.
@Suite struct CapturePermissionProbeTests {
    @Test func capturedAudioMeansGranted() {
        #expect(CapturePermissionProbe.verdict(callbacks: 30, inputPeak: 0.0001) == .granted)
    }

    /// Observed on macOS 27 after "Don't Allow": IO runs, every sample is zero.
    @Test func runningButSilentMeansDenied() {
        #expect(CapturePermissionProbe.verdict(callbacks: 30, inputPeak: 0) == .denied)
    }

    @Test func tooFewCallbacksToTellIsInconclusive() {
        #expect(CapturePermissionProbe.verdict(callbacks: 0, inputPeak: 0) == nil)
        #expect(CapturePermissionProbe.verdict(callbacks: 9, inputPeak: 0) == nil)
    }

    @Test func garbageIsNotProofOfCapture() {
        #expect(CapturePermissionProbe.verdict(callbacks: 30, inputPeak: .nan) == nil)
    }

    @Test func theSignalIsAValidQuietWavFile() throws {
        let file = CapturePermissionProbe.signalFile(sampleRate: 48_000)
        #expect(file.count == 44 + 24_000 * 2)
        #expect(String(decoding: file.prefix(4), as: UTF8.self) == "RIFF")
        let samples = file.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(samples.map { abs(Int($0)) }.max() == 8)
        #expect(samples.contains { $0 != 0 })
    }
}
