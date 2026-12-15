import AudioCore
import CoreAudio
import Testing

@Suite struct StripTests {
    private func makeStrip(sampleRate: Double = 48_000) -> OpaquePointer {
        sc_strip_create(sampleRate)!
    }

    @Test func unityIsBitExact() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.25, -0.5, 0.75, -1.0, 0.125, 0.0]
        var output = [Float](repeating: 9, count: 6)
        sc_strip_process(strip, input, 2, &output, 2, 3)
        #expect(output == input)
    }

    @Test func gainChangeRampsOverTenMs() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_set_gain(strip, 0)
        let input = [Float](repeating: 1.0, count: 1024)
        var output = [Float](repeating: 9, count: 1024)
        sc_strip_process(strip, input, 1, &output, 1, 1024)

        #expect(output[0] > 0.99)
        #expect(output[479] == 0)
        #expect(output[480...].allSatisfy { $0 == 0 })
        let maxStep = zip(output, output.dropFirst()).map { abs($0 - $1) }.max() ?? 1
        #expect(maxStep <= 1.0 / 480.0 + 1e-6)
    }

    @Test func resetGainSnapsSoThatTheFirstCycleFadesInFromSilence() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        sc_strip_reset_gain(strip, 0)
        let input = [Float](repeating: 1.0, count: 960)
        var output = [Float](repeating: 9, count: 960)

        sc_strip_process(strip, input, 1, &output, 1, 256)
        #expect(output[..<256].allSatisfy { $0 == 0 })

        sc_strip_set_gain(strip, 0.5)
        sc_strip_process(strip, input, 1, &output, 1, 960)
        #expect(output[0] > 0 && output[0] < 0.01)
        #expect(output[959] == 0.5)
    }

    @Test func monoInputFeedsEveryOutputChannel() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.1, 0.2, 0.3]
        var output = [Float](repeating: 9, count: 6)
        sc_strip_process(strip, input, 1, &output, 2, 3)
        #expect(output == [0.1, 0.1, 0.2, 0.2, 0.3, 0.3])
    }

    /// An app's strip hears the app as stereo. On a surround output that
    /// belongs in the front pair only: copied round, the left channel would
    /// also come out of the centre and a rear speaker.
    @Test func stereoIntoSurroundFillsOnlyTheFrontPair() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.1, 0.2, 0.3, 0.4]
        var output = [Float](repeating: 9, count: 12)
        sc_strip_process(strip, input, 2, &output, 6, 2)
        #expect(output == [0.1, 0.2, 0, 0, 0, 0, 0.3, 0.4, 0, 0, 0, 0])
    }

    /// A one-channel output (a headset in call mode) must carry both sides
    /// of what the app plays, not the left side alone.
    @Test func stereoIntoMonoIsTheAverageOfBothSides() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.2, 0.4, -0.6, 0.2, 0.5, 0.5]
        var output = [Float](repeating: 9, count: 3)
        sc_strip_process(strip, input, 2, &output, 1, 3)
        #expect(abs(output[0] - 0.3) < 1e-7)
        #expect(abs(output[1] - -0.2) < 1e-7)
        #expect(output[2] == 0.5)
    }

    @Test func aBrokenSampleOnOneSideDoesNotSilenceTheOther() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [.nan, 0.4]
        var output: [Float] = [9]
        sc_strip_process(strip, input, 2, &output, 1, 1)
        #expect(abs(output[0] - 0.2) < 1e-7)
        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.nan_guard_hits == 1)
    }

    @Test func moreInputChannelsThanOutputKeepsTheFirstOnes() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6]
        var output = [Float](repeating: 9, count: 4)
        sc_strip_process(strip, input, 3, &output, 2, 2)
        #expect(output == [0.1, 0.2, 0.4, 0.5])
    }

    @Test func nullInputWritesSilence() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        var output = [Float](repeating: 9, count: 8)
        sc_strip_process(strip, nil, 0, &output, 2, 4)
        #expect(output.allSatisfy { $0 == 0 })
    }

    @Test func nanAndInfBecomeZeroAndAreCounted() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [.nan, .infinity, 0.5, -0.5]
        var output = [Float](repeating: 9, count: 4)
        sc_strip_process(strip, input, 1, &output, 1, 4)
        #expect(output == [0, 0, 0.5, -0.5])

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.nan_guard_hits == 2)
    }

    @Test func statsCountCallbacksAndResetPeaks() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }
        let input: [Float] = [0.25, -0.75, 0.5, 0.0]
        var output = [Float](repeating: 0, count: 4)
        sc_strip_process(strip, input, 1, &output, 1, 4)
        sc_strip_process(strip, input, 1, &output, 1, 4)

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.callbacks == 2)
        #expect(stats.frames == 8)
        #expect(stats.input_peak == 0.75)
        #expect(stats.output_peak == 0.75)

        sc_strip_read_stats(strip, &stats)
        #expect(stats.input_peak == 0)
        #expect(stats.callbacks == 2)
    }

    @Test func ioProcRendersFirstBufferAndSilencesTheRest() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }

        var inSamples: [Float] = [0.1, -0.1, 0.2, -0.2]          // 2 frames, stereo interleaved
        var outSamples = [Float](repeating: 9, count: 4)
        var extraSamples = [Float](repeating: 9, count: 4)
        let byteSize = UInt32(4 * MemoryLayout<Float>.size)

        inSamples.withUnsafeMutableBytes { inBytes in
            outSamples.withUnsafeMutableBytes { outBytes in
                extraSamples.withUnsafeMutableBytes { extraBytes in
                    let input = AudioBufferList.allocate(maximumBuffers: 1)
                    let output = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
                    input[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: byteSize, mData: inBytes.baseAddress)
                    output[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: byteSize, mData: outBytes.baseAddress)
                    output[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: byteSize, mData: extraBytes.baseAddress)
                    var time = AudioTimeStamp()
                    let status = sc_strip_ioproc(
                        0, &time, input.unsafePointer, &time, output.unsafeMutablePointer, &time,
                        UnsafeMutableRawPointer(strip)
                    )
                    #expect(status == 0)
                }
            }
        }
        #expect(outSamples == [0.1, -0.1, 0.2, -0.2])
        #expect(extraSamples.allSatisfy { $0 == 0 })
    }

    /// A meter-only session has a tap to read and nothing to render to.
    @Test func anIOProcWithoutOutputStillMetersItsInput() {
        let strip = makeStrip()
        defer { sc_strip_destroy(strip) }

        var inSamples: [Float] = [0.1, -0.6, 0.2, -0.2]
        let byteSize = UInt32(4 * MemoryLayout<Float>.size)
        inSamples.withUnsafeMutableBytes { inBytes in
            let input = AudioBufferList.allocate(maximumBuffers: 1)
            let output = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
            input[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: byteSize, mData: inBytes.baseAddress)
            output.unsafeMutablePointer.pointee.mNumberBuffers = 0
            var time = AudioTimeStamp()
            let status = sc_strip_ioproc(
                0, &time, input.unsafePointer, &time, output.unsafeMutablePointer, &time,
                UnsafeMutableRawPointer(strip)
            )
            #expect(status == 0)
        }

        var meter = sc_strip_meter()
        sc_strip_read_meter(strip, &meter)
        #expect(meter.input_peak == 0.6)
        #expect(meter.output_peak == 0)

        var stats = sc_strip_stats()
        sc_strip_read_stats(strip, &stats)
        #expect(stats.callbacks == 1)
        #expect(stats.frames == 2)
        #expect(stats.input_peak == 0.6)
    }

    @Test func abiVersionIsThree() {
        #expect(sc_core_abi_version() == 3)
    }

    /// A broken driver can report any sample rate; the ramp length is
    /// computed from it, so an unusable one must not get as far as a strip.
    @Test func createRejectsUnusableSampleRates() {
        #expect(sc_strip_create(.nan) == nil)
        #expect(sc_strip_create(.infinity) == nil)
        #expect(sc_strip_create(0) == nil)
        #expect(sc_strip_create(-48_000) == nil)
        #expect(sc_strip_create(1e12) == nil)
    }
}
