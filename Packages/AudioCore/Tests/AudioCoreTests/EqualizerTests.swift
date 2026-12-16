import AudioCore
import Foundation
import Testing

/// The ten-band equaliser and the balance of a strip.
@Suite struct EqualizerTests {
    static let rate = 48_000.0

    private func makeStrip(_ sampleRate: Double = rate) -> OpaquePointer { sc_strip_create(sampleRate)! }

    private func gains(_ set: [Int: Float]) -> [Float] {
        (0..<Int(SC_EQ_BANDS)).map { set[$0] ?? 0 }
    }

    private func sine(_ frequency: Double, amplitude: Float, seconds: Double, rate: Double = rate) -> [Float] {
        (0..<Int(seconds * rate)).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    /// Runs a mono signal through the strip in blocks, as a device would.
    private func run(_ strip: OpaquePointer, _ input: [Float], channels: UInt32 = 1) -> [Float] {
        var output = [Float](repeating: 9, count: input.count)
        let block = 512 * Int(channels)
        var offset = 0
        while offset < input.count {
            let count = min(block, input.count - offset)
            input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { target in
                    sc_strip_process(
                        strip, source.baseAddress! + offset, channels, target.baseAddress! + offset, channels,
                        UInt32(count) / channels
                    )
                }
            }
            offset += count
        }
        return output
    }

    private func peak(_ samples: ArraySlice<Float>) -> Float { samples.map { abs($0) }.max() ?? 0 }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    /// How much louder a steady tone comes out than it went in, once the
    /// filter has settled. By energy and not by the highest sample: a high
    /// tone has only a few samples to a wave, and the highest of them says
    /// little about how loud the wave is.
    private func settledLevel(_ set: [Int: Float], at frequency: Double, amplitude: Float = 0.1) -> Float {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains(set), 0)
        let input = sine(frequency, amplitude: amplitude, seconds: 1)
        let output = run(strip, input)
        return Float(rms(output[(output.count / 2)...]) / rms(input[(input.count / 2)...]))
    }

    @Test func abiVersionIsFour() {
        #expect(sc_core_abi_version() == 4)
    }

    @Test func theBandsAreTenOctavesFromThirtyOneHertz() {
        #expect(SC_EQ_BANDS == 10)
        let centres = (0..<10).map { sc_eq_band_frequency(UInt32($0)) }
        #expect(centres == [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000])
        #expect(sc_eq_band_frequency(10) == 0)
    }

    @Test func aFlatEqualizerIsBitExact() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([:]), 0)
        let input = (0..<4096).map { Float(sin(Double($0) * 0.37)) * 0.8 }
        #expect(run(strip, input) == input)
    }

    @Test func aBandRaisesItsOwnFrequencyByItsGain() {
        let level = settledLevel([5: 6], at: 1000)
        #expect(abs(level - Float(pow(10, 6.0 / 20))) < 0.01)
        let lowered = settledLevel([5: -12], at: 1000)
        #expect(abs(lowered - Float(pow(10, -12.0 / 20))) < 0.005)
    }

    @Test func aBandLeavesFarFrequenciesAlone() {
        #expect(abs(settledLevel([5: 12], at: 62.5) - 1) < 0.02)
        #expect(abs(settledLevel([5: 12], at: 16000) - 1) < 0.02)
    }

    @Test func whatIsMeasuredIsWhatTheFormulaSays() {
        let set: [Int: Float] = [1: 4, 3: -6, 5: 9, 6: -3, 8: 12]
        for frequency in [40.0, 100, 250, 700, 1000, 1500, 3000, 8000, 12000] {
            let expected = sc_eq_response(gains(set), 0, Self.rate, frequency)
            let measured = settledLevel(set, at: frequency, amplitude: 0.05)
            #expect(abs(measured - expected) / expected < 0.01, "at \(frequency) Hz")
        }
    }

    @Test func thePreampIsAPlainGain() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([:]), -6)
        let output = run(strip, sine(1000, amplitude: 0.5, seconds: 0.5))
        #expect(abs(peak(output[(output.count / 2)...]) - 0.5 * Float(pow(10, -6.0 / 20))) < 0.001)
        #expect(abs(sc_eq_response(gains([:]), -6, Self.rate, 1000) - Float(pow(10, -6.0 / 20))) < 1e-5)
    }

    /// The null test: a setting and its opposite, one after the other, give
    /// back what went in.
    @Test func oppositeSettingsCancel() {
        let set: [Int: Float] = [0: 5, 2: -7, 5: 12, 7: -4, 9: 6]
        let first = makeStrip(), second = makeStrip()
        defer { sc_strip_destroy(first); sc_strip_destroy(second) }
        sc_strip_set_eq(first, gains(set), 0)
        sc_strip_set_eq(second, gains(set.mapValues { -$0 }), 0)
        // A little of everything: three tones that share no harmonics.
        let input = zip(zip(sine(90, amplitude: 0.05, seconds: 1), sine(1234, amplitude: 0.05, seconds: 1)), sine(9000, amplitude: 0.05, seconds: 1))
            .map { $0.0.0 + $0.0.1 + $0.1 }
        let output = run(second, run(first, input))
        let residual = zip(input, output).map { abs($0 - $1) }[(input.count / 2)...].max() ?? 1
        #expect(residual < 1e-4)
    }

    @Test func aChangeComesInOverTenMillisecondsWithoutAClick() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let tone = sine(1000, amplitude: 0.1, seconds: 0.2)
        _ = run(strip, tone)
        sc_strip_set_eq(strip, gains([5: 12]), 0)
        let output = run(strip, tone)
        let final = 0.1 * Float(pow(10, 12.0 / 20))
        // Not there at once, there soon after.
        #expect(peak(output[0..<96]) < final * 0.5)
        #expect(abs(peak(output[4800...]) - final) < final * 0.02)
        // No step larger than the loudest tone could make by itself.
        let largestStep = zip(output, output.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        #expect(largestStep < final * Float(2 * Double.pi * 1000 / Self.rate) * 1.1)
    }

    /// A boost in the equaliser can push a loud sound past full scale even
    /// with the volume at 100%: the limiter has to act then too.
    @Test func anEqualizerBoostNeverPassesTheCeiling() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([5: 12]), 0)
        let output = run(strip, sine(1000, amplitude: 0.9, seconds: 0.5))
        #expect(peak(output[...]) <= SC_LIMITER_CEILING + 1e-6)
        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.limiter_reduction < 1)
    }

    @Test func silenceComesOutAsExactSilence() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([0: 12, 5: 12]), 0)
        _ = run(strip, sine(40, amplitude: 0.5, seconds: 0.5))
        let output = run(strip, [Float](repeating: 0, count: 96_000))
        #expect(output[72_000...].allSatisfy { $0 == 0 })
    }

    @Test func aBandAboveWhatTheRateCanCarryIsLeftOut() {
        let strip = makeStrip(22_050)
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([9: 12]), 0)
        let input = sine(1000, amplitude: 0.5, seconds: 0.1, rate: 22_050)
        #expect(run(strip, input) == input)
        #expect(sc_eq_response(gains([9: 12]), 0, 22_050, 1000) == 1)
    }

    @Test func nonsenseSettingsAreHeldInRange() {
        #expect(abs(sc_eq_response(gains([5: 99]), 0, Self.rate, 1000) - Float(pow(10, Double(SC_EQ_MAX_DB) / 20))) < 0.01)
        #expect(sc_eq_response(gains([5: .nan]), .nan, Self.rate, 1000) == 1)
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, gains([5: .infinity, 2: .nan]), .nan)
        let output = run(strip, sine(1000, amplitude: 0.01, seconds: 0.5))
        #expect(output.allSatisfy { $0.isFinite })
    }

    // MARK: Balance

    private func stereo(_ left: Float, _ right: Float, frames: Int) -> [Float] {
        (0..<frames).flatMap { _ in [left, right] }
    }

    @Test func centredBalanceIsBitExact() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_balance(strip, 0)
        let input = (0..<2048).map { Float(sin(Double($0) * 0.21)) * 0.7 }
        #expect(run(strip, input, channels: 2) == input)
    }

    @Test func balanceTurnsDownTheOtherSideOnly() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_balance(strip, 1)
        var output = run(strip, stereo(0.5, 0.5, frames: 2400), channels: 2)
        #expect(output[output.count - 2] == 0)
        #expect(output[output.count - 1] == 0.5)
        sc_strip_set_balance(strip, -0.5)
        output = run(strip, stereo(0.5, 0.5, frames: 2400), channels: 2)
        #expect(output[output.count - 2] == 0.5)
        #expect(abs(output[output.count - 1] - 0.25) < 1e-6)
    }

    @Test func balanceMovesWithoutAClick() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        _ = run(strip, stereo(0.5, 0.5, frames: 64), channels: 2)
        sc_strip_set_balance(strip, 1)
        let output = run(strip, stereo(0.5, 0.5, frames: 960), channels: 2)
        let left = stride(from: 0, to: output.count, by: 2).map { output[$0] }
        #expect(left[0] > 0.49)
        #expect(left.last == 0)
        let largestStep = zip(left, left.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        #expect(largestStep < 0.5 / 400)
    }

    @Test func balanceMeansNothingToASingleChannel() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_balance(strip, 1)
        let input = [Float](repeating: 0.5, count: 2400)
        #expect(run(strip, input) == input)
    }
}
