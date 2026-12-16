import AudioCore
import CoreAudio
import Testing

/// The matrix of connections in front of a strip: what a source of a virtual
/// device, or a device that is listened to, is sent through.
@Suite struct MatrixTests {
    private final class Rig {
        let strip: OpaquePointer
        private var moment = 0.0

        init(first: UInt32 = 0, streams: UInt32 = 1, rate: Double = 48_000) {
            strip = sc_strip_create(rate)!
            #expect(sc_strip_use_matrix(strip))
            sc_strip_set_input_streams(strip, first, streams)
        }
        deinit { sc_strip_destroy(strip) }

        /// `to[c]`: the input channels that go to channel c.
        func connect(_ to: [[Int]]) {
            let masks = to.map { $0.reduce(UInt64(0)) { $0 | 1 << UInt64($1) } }
            sc_strip_set_matrix(strip, masks, UInt32(masks.count))
        }

        /// One cycle. `streams`: samples and channel count of each input stream.
        func cycle(_ streams: [([Float], Int)?], out channels: Int, frames: Int) -> [Float] {
            let input = AudioBufferList.allocate(maximumBuffers: max(1, streams.count))
            let output = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
            var held: [UnsafeMutablePointer<Float>] = []
            defer { held.forEach { $0.deallocate() } }
            for (index, stream) in streams.enumerated() {
                guard let stream else {
                    input[index] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(frames * 8), mData: nil)
                    continue
                }
                let memory = UnsafeMutablePointer<Float>.allocate(capacity: stream.0.count)
                memory.initialize(from: stream.0, count: stream.0.count)
                held.append(memory)
                input[index] = AudioBuffer(
                    mNumberChannels: UInt32(stream.1), mDataByteSize: UInt32(stream.0.count * 4), mData: memory
                )
            }
            var result = [Float](repeating: 9, count: frames * channels)
            result.withUnsafeMutableBytes { bytes in
                output[0] = AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
                )
                var time = AudioTimeStamp()
                time.mSampleTime = moment
                time.mFlags = .sampleTimeValid
                _ = sc_strip_ioproc(
                    0, &time, input.unsafePointer, &time, output.unsafeMutablePointer, &time,
                    UnsafeMutableRawPointer(strip)
                )
            }
            moment += Double(frames)
            return result
        }

        var stats: sc_strip_stats {
            var stats = sc_strip_stats()
            sc_strip_read_stats(strip, &stats)
            return stats
        }
    }

    private func noise(_ count: Int) -> [Float] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in Float.random(in: -0.9...0.9, using: &generator) }
    }

    @Test func straightThroughIsBitExactInCyclesOfAnyLength() {
        let rig = Rig()
        rig.connect([[0], [1]])
        for frames in [1, 64, 511, 512, 513, 4096] {
            let sound = noise(frames * 2)
            #expect(rig.cycle([(sound, 2)], out: 2, frames: frames) == sound)
        }
    }

    @Test func aConnectionCanGoAnywhere() {
        let rig = Rig()
        // Left to channel 4, right to 1 and 3, nothing to 2.
        rig.connect([[1], [], [1], [0]])
        #expect(rig.cycle([([0.25, 0.5], 2)], out: 4, frames: 1) == [0.5, 0, 0.5, 0.25])
    }

    @Test func channelsThatMeetAreAdded() {
        let rig = Rig()
        rig.connect([[0, 2], [1, 3]])
        #expect(rig.cycle([([0.25, 0.5, 0.125, 0.25], 4)], out: 2, frames: 1) == [0.375, 0.75])
    }

    @Test func sixtyFourByItself() {
        let rig = Rig()
        rig.connect((0..<64).map { [63 - $0] })
        let frames = 600
        let sound = noise(frames * 64)
        let out = rig.cycle([(sound, 64)], out: 64, frames: frames)
        var wrong = 0
        for frame in 0..<frames {
            for channel in 0..<64 where out[frame * 64 + channel] != sound[frame * 64 + 63 - channel] { wrong += 1 }
        }
        #expect(wrong == 0)
    }

    @Test func theStreamsAheadOfItsOwnAreNotHeard() {
        let rig = Rig(first: 1, streams: 2)
        rig.connect([[0], [2]])
        // Stream 0 is a microphone that belongs to somebody else; ours are
        // a stereo one and a mono one after it.
        let out = rig.cycle([([0.9], 1), ([0.25, 0.5], 2), ([0.125], 1), ([0.9], 1)], out: 2, frames: 1)
        #expect(out == [0.25, 0.125])
    }

    @Test func aPlainStripReadsTheStreamItIsToldTo() {
        let strip = Rig(first: 1)
        sc_strip_set_matrix(strip.strip, [1], 1)
        #expect(strip.cycle([nil, ([0.5], 1)], out: 1, frames: 1) == [0.5])

        let plain = sc_strip_create(48_000)!
        defer { sc_strip_destroy(plain) }
        sc_strip_set_input_streams(plain, 1, 1)
        var samples: [Float] = [0.25, 0.5], other: [Float] = [0.9, 0.9], out: [Float] = [9, 9]
        let input = AudioBufferList.allocate(maximumBuffers: 2), output = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(input.unsafeMutablePointer); free(output.unsafeMutablePointer) }
        samples.withUnsafeMutableBytes { a in other.withUnsafeMutableBytes { b in out.withUnsafeMutableBytes { c in
            input[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: b.baseAddress)
            input[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: a.baseAddress)
            output[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: c.baseAddress)
            var time = AudioTimeStamp()
            _ = sc_strip_ioproc(0, &time, input.unsafePointer, &time, output.unsafeMutablePointer, &time, UnsafeMutableRawPointer(plain))
        } } }
        #expect(out == [0.25, 0.5])
    }

    @Test func missingStreamsAreSilence() {
        let rig = Rig(first: 3)
        rig.connect([[0], [1]])
        #expect(rig.cycle([([0.5, 0.5], 2)], out: 2, frames: 1) == [0, 0])
        let gone = Rig(first: 0)
        gone.connect([[0], [1]])
        #expect(gone.cycle([nil], out: 2, frames: 2) == [0, 0, 0, 0])
    }

    /// An empty stream ahead of a full one must not be read as if it were
    /// as long as the full one.
    @Test func anEmptyStreamIsSilentAndAShortOneEndsTheCycle() {
        let rig = Rig(streams: 2)
        rig.connect([[0], [1]])
        #expect(rig.cycle([([], 1), ([0.5, 0.5], 1)], out: 2, frames: 2) == [0, 0.5, 0, 0.5])
        #expect(rig.cycle([([0.25, 0.25], 1), ([0.5], 1)], out: 2, frames: 2) == [0.25, 0.5, 0, 0])
    }

    /// Two sources that meet may pass full scale together.
    @Test func whatMeetsNeverPassesFullScale() {
        let rig = Rig()
        rig.connect([[0, 1]])
        let loud = [Float](repeating: 0.9, count: 2048)
        let out = rig.cycle([(loud, 2)], out: 1, frames: 1024)
        #expect(out.allSatisfy { $0 <= 0.981 && $0 > 0.9 })
        // One of them alone, however loud, is left as it is.
        let alone = Rig()
        alone.connect([[0], [1]])
        #expect(alone.cycle([([1, -1], 2)], out: 2, frames: 1) == [1, -1])
    }

    /// Made and broken while the sound plays, a connection fades.
    @Test func aConnectionTakesTenMilliseconds() {
        let rig = Rig()
        rig.connect([[0], []])
        let ones = [Float](repeating: 0.5, count: 960)
        _ = rig.cycle([(ones, 1)], out: 2, frames: 960)
        rig.connect([[], [0]])
        let out = rig.cycle([(ones, 1)], out: 2, frames: 960)
        let left = stride(from: 0, to: 1920, by: 2).map { out[$0] }
        let right = stride(from: 1, to: 1920, by: 2).map { out[$0] }
        #expect(left[0] > 0.49 && right[0] < 0.01)
        #expect(left[480...].allSatisfy { $0 == 0 })
        #expect(right[480...].allSatisfy { $0 == 0.5 })
        for side in [left, right] {
            let step = zip(side, side.dropFirst()).map { abs($0 - $1) }.max() ?? 1
            #expect(step <= 0.5 / 480 + 1e-5)
        }
    }

    @Test func theVolumeCountsAfterTheMatrix() {
        let rig = Rig()
        rig.connect([[0], [0]])
        sc_strip_reset_gain(rig.strip, 0.5)
        #expect(rig.cycle([([0.5], 1)], out: 2, frames: 1) == [0.25, 0.25])
    }

    @Test func aBrokenSampleCostsOnlyItself() {
        let rig = Rig()
        rig.connect([[0, 1]])
        #expect(rig.cycle([([.nan, 0.5], 2)], out: 1, frames: 1) == [0.5])
        #expect(rig.stats.nan_guard_hits == 1)
    }

    /// The watchdog asks whether sound comes in at all: a source that is
    /// playing on a channel nobody connected is not broken.
    @Test func whatComesInIsMeasuredConnectedOrNot() {
        let rig = Rig()
        rig.connect([[1]])
        _ = rig.cycle([([0.5, 0], 2)], out: 1, frames: 1)
        let stats = rig.stats
        #expect(stats.input_peak == 0.5)
        #expect(stats.output_peak == 0)
    }

    @Test func moreRowsThanThereAreDoNoHarm() {
        let rig = Rig()
        rig.connect(Array(repeating: [0], count: 200))
        #expect(rig.cycle([([0.5], 1)], out: 2, frames: 1) == [0.5, 0.5])
    }
}
