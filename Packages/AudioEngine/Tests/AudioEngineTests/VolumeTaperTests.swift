import AudioEngine
import Testing

/// These pin only what every valid curve must satisfy. The shape of the curve
/// is a product decision and is deliberately not tested.
@Suite struct VolumeTaperTests {
    @Test func endpoints() {
        #expect(VolumeTaper.gain(forSlider: 0) == 0)
        #expect(VolumeTaper.gain(forSlider: 1) == 1)
    }

    @Test func neverDecreases() {
        let gains = (0...100).map { VolumeTaper.gain(forSlider: Float($0) / 100) }
        #expect(zip(gains, gains.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func clampsOutOfRangeInput() {
        #expect(VolumeTaper.gain(forSlider: -1) == 0)
        #expect(VolumeTaper.gain(forSlider: 2) == 1)
    }

    @Test func inverseRoundTrips() {
        for step in 1...20 {
            let position = Float(step) * 0.05
            let back = VolumeTaper.slider(forGain: VolumeTaper.gain(forSlider: position))
            #expect(abs(back - position) < 0.005, "position \(position) came back as \(back)")
        }
    }
}
