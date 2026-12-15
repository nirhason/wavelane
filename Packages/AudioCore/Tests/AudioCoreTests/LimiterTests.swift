import AudioCore
import Foundation
import Testing

/// Above 100% a strip can ask for more than the output can carry. The limiter
/// turns the whole signal down just enough, and lets go again afterwards.
@Suite struct LimiterTests {
    private static let rate = 48_000.0
    /// The gain ramp is 10 ms; anything after this many frames is settled.
    private static let settled = 480

    private func makeStrip(gain: Float) -> OpaquePointer {
        let strip = sc_strip_create(Self.rate)!
        sc_strip_reset_gain(strip, gain)
        return strip
    }

    private func process(_ strip: OpaquePointer, _ input: [Float], channels: UInt32 = 1) -> [Float] {
        var output = [Float](repeating: 9, count: input.count)
        sc_strip_process(strip, input, channels, &output, channels, UInt32(input.count) / channels)
        return output
    }

    private func sine(amplitude: Float, seconds: Double, channels: Int = 1) -> [Float] {
        let frames = Int(Self.rate * seconds)
        var samples = [Float](repeating: 0, count: frames * channels)
        for frame in 0..<frames {
            let value = amplitude * Float(sin(2 * Double.pi * 440 * Double(frame) / Self.rate))
            for channel in 0..<channels { samples[frame * channels + channel] = value }
        }
        return samples
    }

    @Test func aQuietSignalIsBoostedExactly() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        let output = process(strip, [Float](repeating: 0.1, count: 2048))
        #expect(output.allSatisfy { abs($0 - 0.4) < 1e-6 })

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.limiter_reduction == 1)
    }

    @Test func aLoudSignalNeverPassesTheCeiling() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        let output = process(strip, sine(amplitude: 0.9, seconds: 1, channels: 2), channels: 2)
        #expect(output.allSatisfy { abs($0) <= SC_LIMITER_CEILING + 1e-6 })
        // It is turned down, not cut off: the loudest moments still reach the ceiling.
        #expect((output.map { abs($0) }.max() ?? 0) > 0.97)

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.limiter_reduction < 0.3)
        #expect(stats.limiter_reduction > 0.25)
    }

    /// Once the limiter has found its level for a steady tone it holds it, so
    /// the tone comes out as a tone: every cycle the same as the one before.
    @Test func aSteadyLoudToneIsNotReshapedCycleByCycle() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        // 480 Hz at 48 kHz: one cycle is exactly 100 frames.
        var input = [Float](repeating: 0, count: 48_000)
        for frame in input.indices { input[frame] = 0.9 * Float(sin(2 * Double.pi * Double(frame) / 100)) }
        let output = process(strip, input)
        for frame in 24_000..<24_100 {
            #expect(abs(output[frame] - output[frame + 100]) < 1e-4)
            #expect(abs(output[frame] - input[frame] * (SC_LIMITER_CEILING / 0.9)) < 2e-3)
        }
    }

    @Test func levelComesBackAfterALoudPassage() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        _ = process(strip, [Float](repeating: 0.9, count: 4800))
        let output = process(strip, [Float](repeating: 0.1, count: 48_000))
        // Held just after the passage, so that it does not pump on every beat.
        #expect(output[48] < 0.2)
        #expect(abs(output[47_999] - 0.4) < 0.004)
    }

    @Test func channelsAreReducedTogether() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        var input = [Float](repeating: 0, count: 4096)
        for frame in 0..<2048 { input[frame * 2] = 0.9; input[frame * 2 + 1] = 0.09 }
        let output = process(strip, input, channels: 2)
        for frame in 0..<2048 {
            #expect(abs(output[frame * 2] - SC_LIMITER_CEILING) < 1e-5)
            #expect(abs(output[frame * 2 + 1] / output[frame * 2] - 0.1) < 1e-4)
        }
    }

    @Test func atOrBelowUnityTheLimiterNeverActs() {
        let strip = makeStrip(gain: 1)
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [1.5, -1.5, 0.25, 1.0]
        #expect(process(strip, input) == input)

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.limiter_reduction == 1)
    }

    @Test func gainIsClampedToFourTimes() {
        let strip = makeStrip(gain: 1)
        defer { sc_strip_destroy(strip) }
        sc_strip_set_gain(strip, 9)
        let output = process(strip, [Float](repeating: 0.1, count: 1024))
        #expect(abs(output[1023] - 0.1 * SC_STRIP_MAX_GAIN) < 1e-6)
    }

    @Test func aGainThatIsNotANumberIsSilence() {
        let strip = makeStrip(gain: 1)
        defer { sc_strip_destroy(strip) }
        sc_strip_set_gain(strip, .nan)
        #expect(process(strip, [Float](repeating: 0.5, count: 1024))[1023] == 0)
        sc_strip_set_gain(strip, -2)
        #expect(process(strip, [Float](repeating: 0.5, count: 1024))[1023] == 0)
    }

    @Test func resetGainIsClampedToo() {
        let strip = makeStrip(gain: 100)
        defer { sc_strip_destroy(strip) }
        #expect(abs(process(strip, [0.1, 0.1])[1] - 0.4) < 1e-6)
    }

    @Test func theMeterHasItsOwnPeaks() {
        let strip = makeStrip(gain: 0.5)
        defer { sc_strip_destroy(strip) }
        _ = process(strip, [0.25, -0.75, 0.5, 0])

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.output_peak == 0.375)

        // The watchdog's read above did not take the meter's peak away.
        var meter = sc_strip_meter()
        sc_strip_read_meter(strip, &meter)
        #expect(meter.output_peak == 0.375)
        #expect(meter.input_peak == 0.75)
        #expect(meter.limiter_reduction == 1)

        sc_strip_read_meter(strip, &meter)
        #expect(meter.output_peak == 0)
        #expect(meter.input_peak == 0)
    }

    @Test func theMeterShowsHowFarTheLimiterTurnedDown() {
        let strip = makeStrip(gain: 4)
        defer { sc_strip_destroy(strip) }
        _ = process(strip, [Float](repeating: 0.49, count: 256))

        var meter = sc_strip_meter()
        sc_strip_read_meter(strip, &meter)
        #expect(abs(meter.limiter_reduction - 0.5) < 1e-4)
        #expect(abs(meter.output_peak - SC_LIMITER_CEILING) < 1e-5)
    }
}
