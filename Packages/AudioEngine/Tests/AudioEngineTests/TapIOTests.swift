@testable import AudioEngine
import CoreAudio
import Foundation
import Testing

/// Pure parts only. Real IO is verified by the closed-loop check.
@Suite struct TapIOTests {
    @Test func aggregateDescriptionMatchesTheSpikedShape() throws {
        let tapUUID = UUID()
        let description = TapIO.aggregateDescription(
            uid: "sc.agg-1", name: "sc.deviceVolume:dell:48000", outputDeviceUID: "dell", tapUUID: tapUUID
        )
        #expect(description["uid"] as? String == "sc.agg-1")
        #expect(description["name"] as? String == "sc.deviceVolume:dell:48000")
        #expect(description["master"] as? String == "dell")
        #expect(description["clock"] as? String == "dell")
        #expect(description["private"] as? Bool == true)
        #expect(description["stacked"] as? Bool == false)
        #expect(description["tapautostart"] as? Bool == true)

        let subdevices = try #require(description["subdevices"] as? [[String: Any]])
        #expect(subdevices.count == 1)
        #expect(subdevices.first?["uid"] as? String == "dell")

        let taps = try #require(description["taps"] as? [[String: Any]])
        #expect(taps.count == 1)
        #expect(taps.first?["uid"] as? String == tapUUID.uuidString)
        #expect(taps.first?["drift"] as? Bool == true)
        #expect(description.count == 9)
    }

    @Test func unknownDeviceThrowsDeviceNotFound() async {
        let spec = SessionSpec(kind: .deviceVolume, deviceUID: "no-such-uid", sampleRate: 48_000, gain: 0.5)
        await #expect(throws: SessionError.deviceNotFound("no-such-uid")) {
            _ = try await SystemSessionBuilder().makeSession(spec)
        }
    }

    private func format(
        id: AudioFormatID = kAudioFormatLinearPCM, flags: AudioFormatFlags, bits: UInt32, channels: UInt32 = 2
    ) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: id, mFormatFlags: flags, mBytesPerPacket: 0, mFramesPerPacket: 1,
            mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: bits, mReserved: 0
        )
    }

    @Test func onlyInterleavedFloat32IsAccepted() {
        let float = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        #expect(TapIO.isInterleavedFloat32(format(flags: float, bits: 32)))
        #expect(!TapIO.isInterleavedFloat32(format(flags: float | kAudioFormatFlagIsNonInterleaved, bits: 32)))
        #expect(TapIO.isInterleavedFloat32(format(flags: float | kAudioFormatFlagIsNonInterleaved, bits: 32, channels: 1)))
        #expect(!TapIO.isInterleavedFloat32(format(flags: kAudioFormatFlagIsSignedInteger, bits: 24)))
        #expect(!TapIO.isInterleavedFloat32(format(flags: float, bits: 64)))
        #expect(!TapIO.isInterleavedFloat32(format(id: kAudioFormatAC3, flags: float, bits: 32)))
        #expect(!TapIO.isInterleavedFloat32(format(flags: float, bits: 32, channels: 0)))
    }
}
