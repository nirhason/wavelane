@testable import AudioEngine
import Foundation
import Testing

/// Virtual devices from the command to the running sessions.
@Suite struct RoutingEngineTests {
    private final class Microphone: @unchecked Sendable {
        private let lock = NSLock()
        private var current: CapturePermission
        private var answer: Bool
        private var questions = 0
        init(_ current: CapturePermission, answer: Bool = true) { self.current = current; self.answer = answer }
        var asked: Int { lock.withLock { questions } }
        func become(_ permission: CapturePermission) { lock.withLock { current = permission } }
        var access: MicrophoneAccess {
            MicrophoneAccess(status: { self.lock.withLock { self.current } }, request: {
                self.lock.withLock {
                    self.questions += 1
                    self.current = self.answer ? .granted : .denied
                    return self.answer
                }
            })
        }
    }

    private struct Rig {
        let hal = FakeHAL()
        let builder = FakeSessionBuilder()
        let clock = FakeClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine: Engine

        init(microphone: MicrophoneAccess = .always, driver: DriverState = .ready, safeMode: Bool = false) {
            hal.simulateDriver(driver)
            hal.simulateProcesses([AppPlanningTests.music])
            engine = Engine(
                hal: hal, sessions: builder, store: ConfigStore(directory: folder),
                now: { [clock] in clock.now }, debounce: .milliseconds(1),
                watchdogInterval: nil, permissionProbe: { _ in .granted }, microphone: microphone, ownPID: 1,
                safeMode: safeMode
            )
        }

        /// The driver has had time to answer, and the event came. A probe or
        /// a microphone answer lets go of its wait before its own replan is
        /// done: the last look waits its turn behind that.
        func settle() async {
            await engine.apply(.lookAtRouting)
            await engine.waitForProbe()
            await engine.waitForMicrophone()
            await engine.apply(.lookAtRouting)
        }

        var running: [SessionSpec] { builder.sessions.filter { $0.stopCount == 0 }.map(\.spec) }
    }

    private let device = VirtualDevice(id: "a", name: "Mix", sources: [
        RoutingSource(kind: .app, reference: "com.apple.Music", name: "Music", links: RoutingSource.firstLinks(channels: 2, into: 2)),
        RoutingSource(kind: .input, reference: "mic", name: "Mic", channels: 1, links: RoutingSource.firstLinks(channels: 1, into: 2)),
    ])

    @Test func aNewDeviceIsPublishedKeptAndFed() async {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        #expect(rig.hal.publishCalls == [[PublishedDevice(device)]])
        await rig.settle()
        #expect(rig.running.map(\.kind) == [.feed, .feed])
        #expect(await rig.engine.currentSnapshot().virtualDevices == [device])
        #expect(ConfigStore(directory: rig.folder).load().virtualDevices == [device])
        // Told once; nothing has changed since.
        await rig.settle()
        #expect(rig.hal.publishCalls.count == 1)
    }

    @Test func offItIsNotThereAndOnItIsBackAsItWas() async {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        var off = device
        off.isOn = false
        await rig.engine.apply(.setVirtualDevice(off))
        #expect(rig.hal.publishCalls.last == [])
        await rig.settle()
        #expect(rig.running.isEmpty)
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        #expect(rig.running.count == 2)
    }

    @Test func removedItIsForgotten() async {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        await rig.engine.apply(.removeVirtualDevice("a"))
        await rig.settle()
        #expect(rig.hal.publishCalls.last == [])
        #expect(rig.running.isEmpty)
        #expect(ConfigStore(directory: rig.folder).load().virtualDevices.isEmpty)
    }

    /// Dragging a slider or drawing a cable never starts a session again:
    /// somebody may be recording.
    @Test func aSliderAndACableChangeTheRunningSession() async throws {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        let built = rig.builder.makeCount
        var changed = device
        changed.sources[0].volume = 0.5
        changed.sources[0].links = [RouteLink(from: 0, to: 1)]
        changed.name = "Another name"
        changed.isOpen = true
        await rig.engine.apply(.setVirtualDevice(changed))
        await rig.settle()
        #expect(rig.builder.makeCount == built)
        let session = try #require(rig.builder.sessions.first { $0.spec.routing?.sourceID == "app:com.apple.Music" })
        #expect(session.setGainCalls == [VolumeTaper.gain(forSlider: 0.5)])
        #expect(session.setRoutesCalls == [[0, 1]])
    }

    /// One source that comes or goes leaves the others alone.
    @Test func anAppThatQuitsDoesNotDisturbTheMicrophone() async throws {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        let microphone = try #require(rig.builder.sessions.first { $0.spec.routing?.inputUID == "mic" })
        rig.hal.simulateProcesses([])
        await rig.settle()
        #expect(rig.running.count == 1)
        rig.hal.simulateProcesses([AppPlanningTests.music])
        await rig.settle()
        #expect(rig.running.count == 2)
        #expect(microphone.stopCount == 0)
    }

    @Test func aMicrophoneThatIsUnpluggedComesBack() async {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        rig.hal.simulateDevices([FakeHAL.builtIn])
        await rig.settle()
        #expect(rig.running.map { $0.routing?.sourceID } == ["app:com.apple.Music"])
        rig.hal.simulateDevices([FakeHAL.builtIn, FakeHAL.mic])
        await rig.settle()
        #expect(rig.running.count == 2)
    }

    @Test func withNoDriverEverythingIsKeptAndNothingRuns() async {
        for state in [DriverState.missing, .notLoaded, .outdated] {
            let rig = Rig(driver: state)
            await rig.engine.start()
            await rig.engine.apply(.setVirtualDevice(device))
            await rig.settle()
            #expect(rig.hal.publishCalls.isEmpty)
            #expect(rig.running.isEmpty)
            let snapshot = await rig.engine.currentSnapshot()
            #expect(snapshot.driver == state)
            #expect(snapshot.virtualDevices == [device])
            // It is installed while the app runs.
            rig.hal.simulateDriver(.ready)
            await rig.settle()
            await rig.settle()
            #expect(rig.running.count == 2)
        }
    }

    @Test func theMicrophoneIsAskedForOnceAndOnlyWhenNeeded() async {
        let microphone = Microphone(.notRequested)
        let rig = Rig(microphone: microphone.access)
        await rig.engine.start()
        await rig.settle()
        #expect(microphone.asked == 0)
        await rig.engine.apply(.setVirtualDevice(VirtualDevice(id: "a", name: "Empty")))
        await rig.settle()
        #expect(microphone.asked == 0)
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        await rig.engine.waitForMicrophone()
        #expect(microphone.asked == 1)
        await rig.settle()
        #expect(rig.running.count == 2)
    }

    /// Sending an app to a virtual device opens it as well.
    @Test func theMicrophoneIsAskedForWhenAnAppIsSentToADevice() async {
        let microphone = Microphone(.notRequested)
        let rig = Rig(microphone: microphone.access)
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(VirtualDevice(id: "a", name: "Empty")))
        await rig.settle()
        await rig.engine.apply(.setAppOutput("com.apple.Music", "dev.wavelane.virtual.a"))
        await rig.settle()
        await rig.engine.waitForMicrophone()
        #expect(microphone.asked == 1)
        #expect(rig.running.map(\.deviceUID) == ["dev.wavelane.virtual.a"])
    }

    @Test func refusedTheMicrophoneIsNoticedWhenItIsGivenLater() async {
        let microphone = Microphone(.notRequested, answer: false)
        let rig = Rig(microphone: microphone.access)
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        await rig.engine.waitForMicrophone()
        await rig.settle()
        #expect(rig.running.isEmpty)
        #expect(await rig.engine.currentSnapshot().microphonePermission == .denied)
        #expect(microphone.asked == 1)
        microphone.become(.granted)
        await rig.settle()
        #expect(rig.running.count == 2)
    }

    @Test func safeModeTouchesNothing() async {
        let rig = Rig(safeMode: true)
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        #expect(rig.hal.publishCalls.isEmpty)
        #expect(rig.running.isEmpty)
    }

    @Test func aSourceThatKeepsFailingIsNamedAndCanBeTriedAgain() async {
        let rig = Rig()
        await rig.engine.start()
        rig.builder.fail(kinds: [.feed])
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        for _ in 0..<3 {
            rig.clock.advance(by: .seconds(4))
            await rig.engine.tick()
        }
        let keys = Set(device.sources.map { MeterBoard.key(source: $0.id, into: device.uid) })
        #expect(await rig.engine.currentSnapshot().routingStopped == keys)
        rig.builder.fail(kinds: [])
        await rig.engine.apply(.retryVirtualDevice("another"))
        #expect(rig.running.isEmpty)
        await rig.engine.apply(.retryVirtualDevice("a"))
        #expect(rig.running.count == 2)
        #expect(await rig.engine.currentSnapshot().routingStopped.isEmpty)
    }

    @Test func theTwoWindowsReadTheirOwnMeters() async {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setAppVolume("com.apple.Music", 0.5))
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        for session in rig.builder.sessions { session.reportMeter(MeterLevel(peak: 0.5)) }
        #expect(Set(rig.engine.meters.read().keys) == ["com.apple.Music"])
        let key = MeterBoard.key(source: "app:com.apple.Music", into: device.uid)
        let read = rig.engine.meters.readRouting()
        #expect(read.count == 2)
        #expect(read[key]?.peak == 0.5)
    }

    @Test func moreDevicesThanFitAreNotMade() async {
        let rig = Rig()
        await rig.engine.start()
        for index in 0..<20 { await rig.engine.apply(.setVirtualDevice(VirtualDevice(id: "\(index)", name: "D"))) }
        #expect(await rig.engine.currentSnapshot().virtualDevices.count == 16)
    }
}
