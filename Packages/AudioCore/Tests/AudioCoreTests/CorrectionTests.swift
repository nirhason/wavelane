import AudioCore
import Foundation
import Testing

/// The third equaliser of a strip: filters placed anywhere, for headphones.
@Suite struct CorrectionTests {
    private static let rate = 48_000.0

    private func filter(_ kind: sc_filter_kind, _ frequency: Float, _ gain: Float, _ q: Float = 0.7) -> sc_filter {
        sc_filter(kind: kind, frequency: frequency, gain_db: gain, q: q)
    }

    private func sine(_ frequency: Double, amplitude: Float = 0.1, seconds: Double = 1) -> [Float] {
        (0..<Int(seconds * Self.rate)).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / Self.rate)) }
    }

    private func run(_ strip: OpaquePointer, _ input: [Float]) -> [Float] {
        var output = [Float](repeating: 9, count: input.count)
        for offset in stride(from: 0, to: input.count, by: 512) {
            let count = min(512, input.count - offset)
            input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { target in
                    sc_strip_process(strip, source.baseAddress! + offset, 1, target.baseAddress! + offset, 1, UInt32(count))
                }
            }
        }
        return output
    }

    private func energy(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    private func measured(_ filters: [sc_filter], preamp: Float, at frequency: Double) -> Float {
        let strip = sc_strip_create(Self.rate)!
        defer { sc_strip_destroy(strip) }
        sc_strip_set_correction(strip, filters, UInt32(filters.count), preamp)
        let input = sine(frequency)
        let output = run(strip, input)
        return Float(energy(output[(output.count / 2)...]) / energy(input[(input.count / 2)...]))
    }

    private func decibels(_ filters: [sc_filter], preamp: Float = 0, at frequency: Double) -> Float {
        20 * log10(sc_correction_response(filters, UInt32(filters.count), preamp, Self.rate, frequency))
    }

    /// What each kind is: its full gain on its own side, half of it at its
    /// frequency, nothing on the other side.
    @Test func aLowShelfMovesWhatIsBelowIt() {
        let shelf = [filter(SC_FILTER_LOW_SHELF, 105, 8)]
        #expect(abs(decibels(shelf, at: 5) - 8) < 0.1)
        #expect(abs(decibels(shelf, at: 105) - 4) < 0.1)
        #expect(abs(decibels(shelf, at: 10_000)) < 0.1)
    }

    @Test func aHighShelfMovesWhatIsAboveIt() {
        let shelf = [filter(SC_FILTER_HIGH_SHELF, 5_000, -6)]
        #expect(abs(decibels(shelf, at: 20)) < 0.1)
        #expect(abs(decibels(shelf, at: 5_000) + 3) < 0.1)
        #expect(abs(decibels(shelf, at: 23_000) + 6) < 0.1)
    }

    @Test func aPeakMovesOnlyWhatIsAroundIt() {
        let peak = [filter(SC_FILTER_PEAK, 1_000, -5, 2)]
        #expect(abs(decibels(peak, at: 1_000) + 5) < 0.01)
        #expect(abs(decibels(peak, at: 30)) < 0.05)
        #expect(abs(decibels(peak, at: 20_000)) < 0.05)
    }

    @Test func whatIsHeardIsWhatTheFormulaSays() {
        let filters = [
            filter(SC_FILTER_LOW_SHELF, 105, 5.5), filter(SC_FILTER_HIGH_SHELF, 10_000, -4),
            filter(SC_FILTER_PEAK, 2_600, -6, 1.8), filter(SC_FILTER_PEAK, 180, 3, 0.5),
        ]
        for frequency in [40.0, 105, 180, 1_000, 2_600, 9_000, 15_000] {
            let expected = sc_correction_response(filters, 4, -5.7, Self.rate, frequency)
            #expect(abs(measured(filters, preamp: -5.7, at: frequency) / expected - 1) < 0.01, "\(frequency) Hz")
        }
    }

    @Test func noCorrectionIsBitExact() {
        let strip = sc_strip_create(Self.rate)!
        defer { sc_strip_destroy(strip) }
        let input = sine(440)
        sc_strip_set_correction(strip, nil, 0, 0)
        #expect(run(strip, input) == input)
        // And again once one was there and was taken away.
        let peak = [filter(SC_FILTER_PEAK, 1_000, 6)]
        sc_strip_set_correction(strip, peak, 1, 0)
        _ = run(strip, input)
        sc_strip_set_correction(strip, nil, 0, 0)
        _ = run(strip, input)
        #expect(run(strip, input) == input)
    }

    /// All twenty, beside both equalisers: no slot is another's.
    @Test func aFullSetLeavesTheEqualizersAlone() {
        let filters = (0..<Int(SC_CORRECTION_FILTERS)).map { filter(SC_FILTER_PEAK, 60 + Float($0) * 400, $0 % 2 == 0 ? 3 : -3, 2) }
        var bands = [Float](repeating: 0, count: Int(SC_EQ_BANDS))
        bands[5] = 6
        let strip = sc_strip_create(Self.rate)!
        defer { sc_strip_destroy(strip) }
        sc_strip_set_eq(strip, bands, 0)
        sc_strip_set_output_eq(strip, bands, -3)
        sc_strip_set_correction(strip, filters, UInt32(filters.count), -4)
        let input = sine(1_000, amplitude: 0.02)
        let output = run(strip, input)
        let expected = sc_eq_response(bands, 0, Self.rate, 1_000) * sc_eq_response(bands, -3, Self.rate, 1_000)
            * sc_correction_response(filters, UInt32(filters.count), -4, Self.rate, 1_000)
        let heard = Float(energy(output[(output.count / 2)...]) / energy(input[(input.count / 2)...]))
        #expect(abs(heard / expected - 1) < 0.01)
    }

    @Test func nonsenseIsIgnored() {
        let bad = [
            filter(SC_FILTER_PEAK, .nan, 6), filter(SC_FILTER_PEAK, 1_000, .nan), filter(SC_FILTER_PEAK, 1_000, 6, 0),
            filter(SC_FILTER_PEAK, -50, 6), filter(SC_FILTER_PEAK, 23_500, 6), filter(sc_filter_kind(9), 1_000, 6),
        ]
        #expect(decibels(bad, at: 1_000) == 0)
        #expect(measured(bad, preamp: .nan, at: 1_000) == 1)
        // More than fit: the ones beyond are left out, not written past the end.
        let many = [sc_filter](repeating: filter(SC_FILTER_PEAK, 1_000, 1), count: 100)
        #expect(abs(decibels(many, at: 1_000) - 20) < 0.01)
    }

    /// A boost past full scale meets the limiter, at any volume.
    @Test func theLimiterGuardsACorrection() {
        let strip = sc_strip_create(Self.rate)!
        defer { sc_strip_destroy(strip) }
        sc_strip_set_correction(strip, [filter(SC_FILTER_PEAK, 1_000, 12)], 1, 0)
        let output = run(strip, sine(1_000, amplitude: 0.9))
        #expect((output.map { abs($0) }.max() ?? 9) <= SC_LIMITER_CEILING + 0.0001)
    }
}
