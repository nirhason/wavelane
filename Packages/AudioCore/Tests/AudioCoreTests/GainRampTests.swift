import AudioCore
import Testing

@Suite struct GainRampTests {
    @Test func unityGainIsBitExact() {
        var ramp = sc_gain_ramp()
        sc_gain_ramp_init(&ramp, 1.0)
        let input: [Float] = [0.25, -0.5, 0.75, -1.0, 0.125, 0.0]
        var buffer = input
        sc_gain_ramp_process(&ramp, &buffer, 3, 2)
        #expect(buffer == input)
    }

    @Test func rampReachesTargetExactlyAndMonotonically() {
        var ramp = sc_gain_ramp()
        sc_gain_ramp_init(&ramp, 1.0)
        sc_gain_ramp_set_target(&ramp, 0.0, 480)

        var buffer = [Float](repeating: 1.0, count: 512)
        sc_gain_ramp_process(&ramp, &buffer, 512, 1)

        // No step is larger than the ramp slope: this is what prevents clicks.
        let maxStep = zip(buffer, buffer.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        #expect(maxStep <= 1.0 / 480.0 + 1e-6)
        #expect(zip(buffer, buffer.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(buffer[479] == 0.0)
        #expect(buffer[511] == 0.0)
        #expect(ramp.remaining == 0)
    }

    @Test func zeroLengthRampJumps() {
        var ramp = sc_gain_ramp()
        sc_gain_ramp_init(&ramp, 0.0)
        sc_gain_ramp_set_target(&ramp, 0.5, 0)
        var buffer: [Float] = [1.0, 1.0]
        sc_gain_ramp_process(&ramp, &buffer, 1, 2)
        #expect(buffer == [0.5, 0.5])
    }

    @Test func bothChannelsOfAFrameShareOneGain() {
        var ramp = sc_gain_ramp()
        sc_gain_ramp_init(&ramp, 1.0)
        sc_gain_ramp_set_target(&ramp, 0.0, 4)
        var buffer = [Float](repeating: 1.0, count: 8)
        sc_gain_ramp_process(&ramp, &buffer, 4, 2)
        for frame in 0..<4 {
            #expect(buffer[frame * 2] == buffer[frame * 2 + 1])
        }
    }
}
