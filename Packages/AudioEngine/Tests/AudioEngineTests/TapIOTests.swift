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

    /// A session that only listens has nothing to render to, so its
    /// aggregate holds the tap alone and opens no output device.
    @Test func aListenOnlyAggregateHoldsTheTapAndNoDevice() throws {
        let tapUUID = UUID()
        let description = TapIO.aggregateDescription(
            uid: "sc.agg-2", name: "sc.meter:x@dell:48000", outputDeviceUID: nil, tapUUID: tapUUID
        )
        #expect(description["master"] == nil)
        #expect(description["clock"] == nil)
        #expect(description["subdevices"] == nil)
        #expect(description["private"] as? Bool == true)
        #expect(description["tapautostart"] as? Bool == true)
        let taps = try #require(description["taps"] as? [[String: Any]])
        #expect(taps.first?["uid"] as? String == tapUUID.uuidString)
        #expect(description.count == 6)
    }

    @Test func theOutputsTapAlwaysLeavesOutOurOwnProcess() {
        #expect(SystemSessionBuilder.tapProcesses(for: .deviceVolume, own: 7, objects: [3, 4]) == [7, 3, 4])
        #expect(SystemSessionBuilder.tapProcesses(for: .deviceVolume, own: 7, objects: [7, 3]) == [7, 3])
    }

    /// Tapping ourselves would capture, and mute, what we render.
    @Test func anAppsTapNeverHoldsOurOwnProcess() {
        #expect(SystemSessionBuilder.tapProcesses(for: .app, own: 7, objects: [3, 4]) == [3, 4])
        #expect(SystemSessionBuilder.tapProcesses(for: .app, own: 7, objects: [7, 3]) == [3])
        #expect(SystemSessionBuilder.tapProcesses(for: .meter, own: 7, objects: [7]) == [])
    }

    /// Reads the real device list; creates nothing.
    @Test func anAppSessionWithNoLivingProcessCannotBeBuilt() async throws {
        let uid = try #require(try SystemHAL().snapshot().defaultOutput)
        for kind in [SessionSpec.Kind.app, .meter] {
            let spec = SessionSpec(
                kind: kind, deviceUID: uid, sampleRate: 48_000, gain: 0.5, appID: "gone", processes: [2_000_000_000]
            )
            await #expect(throws: SessionError.noProcesses) {
                _ = try await SystemSessionBuilder().makeSession(spec)
            }
        }
    }

    @Test func anAppSessionOnAnUnknownDeviceThrowsDeviceNotFound() async {
        let spec = SessionSpec(
            kind: .app, deviceUID: "no-such-uid", sampleRate: 48_000, gain: 0.5, appID: "a", processes: [getpid()]
        )
        await #expect(throws: SessionError.deviceNotFound("no-such-uid")) {
            _ = try await SystemSessionBuilder().makeSession(spec)
        }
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
