import AudioEngine
import Testing

@Suite struct BoostMappingTests {
    @Test func fullVolumeIsUntouched() {
        #expect(BoostMapping.gain(forVolume: 1) == 1)
    }

    @Test func belowFullItIsTheVolumeSlidersCurve() {
        for volume: Float in [0, 0.03, 0.25, 0.5, 0.9] {
            #expect(BoostMapping.gain(forVolume: volume) == VolumeTaper.gain(forSlider: volume))
        }
    }

    @Test func theTopIsFourTimes() {
        #expect(abs(BoostMapping.gain(forVolume: 4) - 4) < 1e-5)
        #expect(BoostMapping.maximum == 4)
    }

    /// Every 100% above full adds the same 4 dB, so halfway up the boost
    /// range is twice as loud a signal, not two and a half times.
    @Test func boostRisesInEqualLoudnessSteps() {
        #expect(abs(BoostMapping.gain(forVolume: 2.5) - 2) < 1e-5)
        let step = BoostMapping.gain(forVolume: 2) / BoostMapping.gain(forVolume: 1)
        #expect(abs(BoostMapping.gain(forVolume: 3) / BoostMapping.gain(forVolume: 2) - step) < 1e-5)
        #expect(abs(BoostMapping.gain(forVolume: 4) / BoostMapping.gain(forVolume: 3) - step) < 1e-5)
    }

    @Test func itNeverGoesDownAsTheVolumeGoesUp() {
        var previous: Float = -1
        for index in 0...80 {
            let gain = BoostMapping.gain(forVolume: Float(index) * 0.05)
            #expect(gain >= previous)
            previous = gain
        }
    }

    @Test func outOfRangeValuesAreBroughtBack() {
        #expect(BoostMapping.gain(forVolume: 9) == BoostMapping.gain(forVolume: 4))
        #expect(BoostMapping.gain(forVolume: -1) == 0)
        #expect(BoostMapping.gain(forVolume: .nan) == 0)
        #expect(BoostMapping.gain(forVolume: .infinity) == BoostMapping.gain(forVolume: 4))
    }
}
