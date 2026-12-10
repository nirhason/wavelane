import AudioEngine
import Foundation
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

    // The chosen curve: equal loudness steps across a 40 dB range.

    private func decibels(_ gain: Float) -> Float { 20 * log10(gain) }

    @Test func everyKeyPressIsTheSameLoudnessStep() {
        // 16 key presses; from the second one up, each is 2.5 dB.
        for step in 2...16 {
            let lower = VolumeTaper.gain(forSlider: Float(step - 1) / 16)
            let upper = VolumeTaper.gain(forSlider: Float(step) / 16)
            #expect(abs(decibels(upper) - decibels(lower) - 2.5) < 0.01, "step \(step)")
        }
    }

    @Test func halfwayIsTwentyDecibelsDown() {
        #expect(abs(decibels(VolumeTaper.gain(forSlider: 0.5)) + 20) < 0.01)
    }

    @Test func theLowestKeyPressIsQuietButAudible() {
        #expect(abs(decibels(VolumeTaper.gain(forSlider: 1.0 / 16)) + 37.5) < 0.01)
    }

    @Test func belowTheLowestKeyPressTheCurveRunsStraightToSilence() {
        let lowest = VolumeTaper.gain(forSlider: 1.0 / 16)
        #expect(abs(VolumeTaper.gain(forSlider: 1.0 / 32) - lowest / 2) < 1e-6)
        #expect(VolumeTaper.gain(forSlider: 1.0 / 64) > 0)
    }

    @Test func inverseRoundTripsAtTheVeryBottomToo() {
        for position: Float in [0, 0.01, 0.03, 0.0625] {
            #expect(abs(VolumeTaper.slider(forGain: VolumeTaper.gain(forSlider: position)) - position) < 0.001)
        }
    }

    @Test func nonsenseInputIsSilence() {
        #expect(VolumeTaper.gain(forSlider: .nan) == 0)
        #expect(VolumeTaper.slider(forGain: .nan) == 0)
    }
}
