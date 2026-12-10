@testable import AudioEngine
import CoreAudio
import Testing

/// Device drivers are third-party code: what they report is not trusted.
@Suite struct AudioObjectTests {
    private func bufferList(claimedBuffers: UInt32, channels: [UInt32]) -> [UInt8] {
        var bytes = [UInt8]()
        func append(_ value: UInt32) { withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) } }
        append(claimedBuffers)
        append(0)                                   // padding before mBuffers
        for count in channels {
            append(count)                           // mNumberChannels
            append(0)                               // mDataByteSize
            append(0); append(0)                    // mData
        }
        return bytes
    }

    @Test func sumsChannelsAcrossBuffers() {
        let bytes = bufferList(claimedBuffers: 2, channels: [2, 1])
        #expect(bytes.withUnsafeBytes { AudioObject.channelCount(bufferListBytes: $0) } == 3)
    }

    @Test func listClaimingMoreBuffersThanItHoldsCountsAsZero() {
        let bytes = bufferList(claimedBuffers: 1000, channels: [2])
        #expect(bytes.withUnsafeBytes { AudioObject.channelCount(bufferListBytes: $0) } == 0)
    }

    @Test func tooShortListCountsAsZero() {
        let bytes: [UInt8] = [1, 0, 0]
        #expect(bytes.withUnsafeBytes { AudioObject.channelCount(bufferListBytes: $0) } == 0)
    }
}
