import AudioEngine
import CoreAudio
import Foundation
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

    /// Asked before a virtual device changes; a device that is not there
    /// keeps nothing from happening.
    @Test func aDeviceThatIsNotThereIsNotRunning() {
        #expect(!SystemHAL().isRunningSomewhere("no.such.device"))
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

    @Test func processesAreListedOnceEachWithRealPIDs() throws {
        let processes = try SystemHAL().snapshot().processes
        #expect(Set(processes.map(\.pid)).count == processes.count)
        #expect(processes.allSatisfy { $0.pid > 0 && !$0.name.isEmpty })
        // An owner is always another process, and an app never has one.
        #expect(processes.allSatisfy { $0.owner?.pid != $0.pid })
        #expect(processes.allSatisfy { !$0.isApp || $0.owner == nil })
    }

    @Test func aPlayingProcessPlaysSomewhereThatExists() throws {
        let snapshot = try SystemHAL().snapshot()
        for process in snapshot.processes where process.isPlaying && process.pid != getpid() {
            #expect(process.outputDevices.isSubset(of: snapshot.devicesWithOtherOutput))
        }
        #expect(snapshot.devicesWithOtherOutput.allSatisfy { !$0.isEmpty })
    }

    /// Found on 2026-12-10: listeners that were "removed" kept firing, each
    /// device change doubled them, and after a few changes the app drowned
    /// in its own events. A private aggregate device changes this process's
    /// device list without touching anything audible.
    @Test func aDeviceChangeIsReportedOnceNotOncePerEarlierChange() async throws {
        let hal = SystemHAL()
        let heard = EventCount()
        let listening = Task {
            for await event in hal.events() where event == .topologyChanged { heard.add() }
        }
        try await Task.sleep(for: .milliseconds(300))
        let changes = 5
        for _ in 0..<changes {
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "listener test",
                kAudioAggregateDeviceUIDKey: "listener-test." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
            ]
            var id = AudioObjectID(kAudioObjectUnknown)
            try #require(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr)
            try await Task.sleep(for: .milliseconds(250))
            AudioHardwareDestroyAggregateDevice(id)
            try await Task.sleep(for: .milliseconds(250))
        }
        try await Task.sleep(for: .milliseconds(500))
        listening.cancel()
        // Each change is an appearance and a disappearance.
        #expect(heard.value >= changes)
        #expect(heard.value <= changes * 2 + 2)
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

    /// What goes wrong is written to the log, and an identifier can be a
    /// hardware address.
    @Test func anErrorNeverNamesTheDevice() {
        let error = #expect(throws: HALError.self) {
            try SystemHAL().setDefaultDevice("no-such-uid", role: .output)
        }
        #expect(error.map { !"\($0)".contains("no-such-uid") } == true)
    }
}

private final class EventCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
