import AudioEngine
import CoreAudio
import Testing

/// These read the real Core Audio HAL of the machine running the tests.
/// No permission is needed to list devices or read volumes.
@Suite struct SystemHALTests {
    @Test func snapshotContainsTheDefaultOutput() throws {
        let snapshot = try SystemHAL().snapshot()
        let uid = try #require(snapshot.defaultOutput)
        let device = try #require(snapshot.devices.first { $0.uid == uid })
        #expect(device.outputChannels > 0)
        #expect(device.isAlive)
    }

    @Test func noDeviceIsListedTwice() throws {
        let devices = try SystemHAL().snapshot().devices
        #expect(Set(devices.map(\.uid)).count == devices.count)
        #expect(devices.allSatisfy { !$0.uid.isEmpty && !$0.name.isEmpty })
    }

    @Test func hardwareLevelIsNilExactlyWhenDeviceLacksHardwareVolume() throws {
        let snapshot = try SystemHAL().snapshot()
        let uid = try #require(snapshot.defaultOutput)
        let device = try #require(snapshot.devices.first { $0.uid == uid })
        #expect((snapshot.hardwareOutputLevel == nil) == !device.hasHardwareOutputVolume)
        if let level = snapshot.hardwareOutputLevel {
            #expect((0...1).contains(level))
        }
    }

    @Test func transportMappingCoversKnownCodes() {
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeBluetooth) == .bluetooth)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeDisplayPort) == .displayPort)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeHDMI) == .hdmi)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeAirPlay) == .airPlay)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeVirtual) == .virtual)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeAggregate) == .aggregate)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeContinuityCaptureWired) == .continuity)
        #expect(Transport(coreAudioCode: kAudioDeviceTransportTypeContinuityCaptureWireless) == .continuity)
        #expect(Transport(coreAudioCode: 0) == .other)
    }

    @Test func settingUnknownDeviceThrows() {
        #expect(throws: HALError.self) {
            try SystemHAL().setDefaultDevice("no-such-uid", role: .output)
        }
        #expect(throws: HALError.self) {
            try SystemHAL().setHardwareLevel(0.5, deviceUID: "no-such-uid", scope: .output)
        }
    }
}
