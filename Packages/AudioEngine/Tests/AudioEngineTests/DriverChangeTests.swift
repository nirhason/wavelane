@testable import AudioEngine
import Foundation
import Testing

/// A virtual device that the driver takes away, or gives another number of
/// channels: nothing of ours does audio on it while the driver changes it.
/// Found on 2026-12-19: a device resized under a running feed hung the audio
/// system for every app.
@Suite struct DriverChangeTests {
    private struct Rig {
        let hal: FakeHAL
        let builder = FakeSessionBuilder()
        let clock = FakeClock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine: Engine

        init(defaultOutput: DeviceUID = "builtin", processes: [AudioProcess] = [AppPlanningTests.music]) {
            hal = FakeHAL(defaultOutput: defaultOutput)
            hal.simulateDriver(.ready)
            hal.simulateProcesses(processes)
            engine = Engine(
                hal: hal, sessions: builder, store: ConfigStore(directory: folder),
                now: { [clock] in clock.now }, debounce: .milliseconds(1),
                watchdogInterval: nil, permissionProbe: { _ in .granted }, microphone: .always, ownPID: 1
            )
        }

        /// A look at the system, as after an event. A probe that answers
        /// lets go of `waitForProbe` before its own replan is done: the last
        /// look waits its turn behind that.
        func settle() async {
            await engine.apply(.lookAtRouting)
            await engine.waitForProbe()
            await engine.apply(.lookAtRouting)
        }

        var running: [SessionSpec] { builder.sessions.filter { $0.stopCount == 0 }.map(\.spec) }
        var feeds: [SessionSpec] { running.filter { $0.kind == .feed } }
        func runningOn(_ uid: DeviceUID) -> [SessionSpec] { running.filter { $0.touches([uid]) } }

        /// Marks in the sessions' own log the moment the driver is told,
        /// with how many times by then it was asked whether a device is busy.
        func markPublishing() {
            hal.whenPublishing { [events = builder.events, hal] _ in
                events.add("publish after \(hal.runningChecks.count) checks")
            }
            builder.events.clear()
        }

        /// How many sessions stopped, and whether all of them did so before
        /// the driver was told.
        var stoppedBeforePublishing: (stops: Int, before: Bool) {
            let log = builder.events.all
            let publish = log.firstIndex { $0.hasPrefix("publish") } ?? log.count
            let stops = log.indices.filter { log[$0].hasPrefix("stop ") }
            return (stops.count, stops.allSatisfy { $0 < publish })
        }
    }

    private let device = VirtualDevice(id: "a", name: "Mix", sources: [
        RoutingSource(kind: .app, reference: "com.apple.Music", name: "Music", links: RoutingSource.firstLinks(channels: 2, into: 2)),
        RoutingSource(kind: .input, reference: "mic", name: "Mic", channels: 1, links: RoutingSource.firstLinks(channels: 1, into: 2)),
    ])

    private func resized(_ channels: Int) -> VirtualDevice {
        var copy = device
        copy.channels = channels
        return copy
    }

    /// Running on the device, with its two feeds.
    private func rigWithDevice() async -> Rig {
        let rig = Rig()
        await rig.engine.start()
        await rig.engine.apply(.setVirtualDevice(device))
        await rig.settle()
        #expect(rig.feeds.count == 2)
        return rig
    }

    // MARK: Stopped first

    @Test func aResizeStopsEverySessionOnTheDeviceBeforeTheDriverIsTold() async {
        let rig = await rigWithDevice()
        rig.hal.simulateLaggingDriver()
        rig.markPublishing()
        await rig.engine.apply(.setVirtualDevice(resized(8)))
        #expect(rig.hal.publishCalls.last == [PublishedDevice(resized(8))])
        #expect(rig.stoppedBeforePublishing.stops == 2)
        #expect(rig.stoppedBeforePublishing.before)
        // Not built again on the device as it still is.
        #expect(rig.runningOn(device.uid).isEmpty)
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        // The system shows it with eight channels: built for those.
        rig.hal.catchUp()
        await rig.settle()
        #expect(rig.feeds.count == 2)
        #expect(rig.feeds.allSatisfy { $0.routing?.deviceChannels == 8 })
    }

    @Test func turningADeviceOffStopsItsSessionsBeforeTheDriverIsTold() async {
        let rig = await rigWithDevice()
        rig.markPublishing()
        var off = device
        off.isOn = false
        await rig.engine.apply(.setVirtualDevice(off))
        #expect(rig.hal.publishCalls.last == [])
        #expect(rig.stoppedBeforePublishing.stops == 2)
        #expect(rig.stoppedBeforePublishing.before)
    }

    @Test func removingADeviceStopsItsSessionsBeforeTheDriverIsTold() async {
        let rig = await rigWithDevice()
        rig.markPublishing()
        await rig.engine.apply(.removeVirtualDevice("a"))
        #expect(rig.hal.publishCalls.last == [])
        #expect(rig.stoppedBeforePublishing.stops == 2)
        #expect(rig.stoppedBeforePublishing.before)
    }

    /// Nothing about the device's audio changes: nobody has to let go.
    @Test func aRenameOrOpeningIsToldAtOnceAndLeavesTheSessionsAlone() async {
        let rig = await rigWithDevice()
        let built = rig.builder.makeCount
        var renamed = device
        renamed.name = "Another name"
        renamed.isOpen = true
        await rig.engine.apply(.setVirtualDevice(renamed))
        #expect(rig.hal.publishCalls.last == [PublishedDevice(renamed)])
        await rig.settle()
        #expect(rig.builder.sessions.allSatisfy { $0.stopCount == 0 })
        #expect(rig.builder.makeCount == built)
        #expect(rig.hal.runningChecks.isEmpty)
    }

    @Test func aNewDeviceIsToldAtOnceAndLeavesTheOthersAlone() async {
        let rig = await rigWithDevice()
        let second = VirtualDevice(id: "b", name: "Second", channels: 4)
        await rig.engine.apply(.setVirtualDevice(second))
        #expect(rig.hal.publishCalls.last == [PublishedDevice(device), PublishedDevice(second)])
        #expect(rig.builder.sessions.allSatisfy { $0.stopCount == 0 })
        #expect(rig.hal.runningChecks.isEmpty)
    }

    // MARK: Waiting for whoever does audio on it

    @Test func aBusyDeviceIsWaitedForBeforeTheDriverIsTold() async {
        let rig = await rigWithDevice()
        rig.hal.simulateRunning(device.uid, forChecks: 3)
        rig.markPublishing()
        await rig.engine.apply(.setVirtualDevice(resized(8)))
        #expect(rig.hal.runningChecks == Array(repeating: device.uid, count: 4))
        #expect(rig.builder.events.all.contains("publish after 4 checks"))
    }

    /// Another app that never lets go must not keep the change from
    /// happening.
    @Test func aDeviceThatStaysBusyIsChangedAnywayAfterASecond() async {
        let rig = await rigWithDevice()
        rig.hal.simulateRunning(device.uid, forChecks: nil)
        let started = ContinuousClock.now
        await rig.engine.apply(.setVirtualDevice(resized(8)))
        let waited = ContinuousClock.now - started
        let checks = Int(Engine.idleWait / Engine.idleCheck) + 1
        #expect(rig.hal.runningChecks.count == checks)
        #expect(rig.hal.publishCalls.last == [PublishedDevice(resized(8))])
        #expect(waited >= Engine.idleWait)
    }

    // MARK: Waiting for the driver

    /// The planner builds no feed on a device of the wrong size anyway; an
    /// app sent to the device has no such check, and is built on it again
    /// once the wait is given up on.
    @Test func aDriverThatNeverShowsTheChangeIsGivenUpOnAfterFiveSeconds() async {
        let rig = Rig()
        await rig.engine.start()
        let target = VirtualDevice(id: "x", name: "X")
        await rig.engine.apply(.setVirtualDevice(target))
        await rig.engine.apply(.setAppOutput("com.apple.Music", target.uid))
        await rig.settle()
        #expect(rig.runningOn(target.uid).map(\.kind) == [.app])
        rig.hal.simulateLaggingDriver()
        var bigger = target
        bigger.channels = 8
        await rig.engine.apply(.setVirtualDevice(bigger))
        rig.clock.advance(by: Engine.driverChangePeriod - .milliseconds(100))
        await rig.engine.tick()
        #expect(rig.runningOn(target.uid).isEmpty)
        rig.clock.advance(by: .milliseconds(100))
        await rig.engine.tick()
        #expect(rig.runningOn(target.uid).map(\.kind) == [.app])
    }

    /// The driver had not even started when the device was wanted back: the
    /// system still shows it as it was, which proves nothing.
    @Test func offAndOnAgainWaitsUntilTheSystemShowsItGoneAndBack() async {
        let rig = await rigWithDevice()
        rig.hal.simulateLaggingDriver()
        var off = device
        off.isOn = false
        await rig.engine.apply(.setVirtualDevice(off))
        await rig.engine.apply(.setVirtualDevice(device))
        #expect(rig.hal.publishCalls.last == [PublishedDevice(device)])
        #expect(rig.runningOn(device.uid).isEmpty)
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        // Gone...
        rig.hal.simulateLaggingDriver(showing: [])
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        // ...and back.
        rig.hal.catchUp()
        await rig.settle()
        #expect(rig.feeds.count == 2)
    }

    @Test func offAndOnAgainNeverSeenGoneIsBuiltOnAfterFiveSeconds() async {
        let rig = await rigWithDevice()
        rig.hal.simulateLaggingDriver()
        var off = device
        off.isOn = false
        await rig.engine.apply(.setVirtualDevice(off))
        await rig.engine.apply(.setVirtualDevice(device))
        rig.hal.catchUp()
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        rig.clock.advance(by: Engine.driverChangePeriod)
        await rig.engine.tick()
        #expect(rig.feeds.count == 2)
    }

    /// 2, 8 and back to 2 before the driver did anything: the device shows
    /// two channels all along, and the driver still has both changes to make.
    @Test func aResizeThatIsTakenBackWaitsUntilTheDriverHasMadeBoth() async {
        let rig = await rigWithDevice()
        rig.hal.simulateLaggingDriver()
        await rig.engine.apply(.setVirtualDevice(resized(8)))
        await rig.engine.apply(.setVirtualDevice(device))
        #expect(rig.hal.publishCalls.suffix(2) == [[PublishedDevice(resized(8))], [PublishedDevice(device)]])
        #expect(rig.runningOn(device.uid).isEmpty)
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        rig.hal.simulateLaggingDriver(showing: [PublishedDevice(resized(8))])
        await rig.settle()
        #expect(rig.runningOn(device.uid).isEmpty)
        rig.hal.catchUp()
        await rig.settle()
        #expect(rig.feeds.count == 2)
        #expect(rig.feeds.allSatisfy { $0.routing?.deviceChannels == 2 })
    }

    // MARK: An app sent to the device

    /// While the device is held back, the app sent to it is where it plays,
    /// as if the device were unplugged: in the output's own tap, with that
    /// output's volume, and never at full level.
    @Test func anAppSentToAChangingDeviceKeepsTheVolumeOfWhereItPlays() async throws {
        let music = audioProcess(10, "com.apple.Music", name: "Music", playing: true, devices: ["dell"])
        let rig = Rig(defaultOutput: "dell", processes: [music])
        await rig.engine.start()
        let target = VirtualDevice(id: "x", name: "X")
        await rig.engine.apply(.setVirtualDevice(target))
        await rig.settle()
        await rig.engine.apply(.setVolume(0.4, of: "dell"))
        await rig.engine.apply(.setAppOutput("com.apple.Music", target.uid))
        await rig.settle()
        #expect(Set(rig.running.map(\.kind)) == [.app, .deviceVolume])
        let output = try #require(rig.builder.sessions.first { $0.spec.kind == .deviceVolume && $0.stopCount == 0 })
        #expect(output.spec.processes == [10])

        rig.hal.simulateLaggingDriver()
        var bigger = target
        bigger.channels = 8
        await rig.engine.apply(.setVirtualDevice(bigger))
        await rig.settle()
        #expect(rig.runningOn(target.uid).isEmpty)
        // Back in the output's tap: turned down with it.
        #expect(output.stopCount == 0)
        #expect(output.spec.processes == [])
        #expect(output.spec.gain == VolumeTaper.gain(forSlider: 0.4))

        rig.hal.catchUp()
        await rig.settle()
        #expect(rig.runningOn(target.uid).map(\.kind) == [.app])
        #expect(output.spec.processes == [10])
    }

    // MARK: Parts

    @Test func theDoomedAreThoseTakenAwayOrResized() {
        let a = PublishedDevice(uid: "a", name: "A", channels: 2, isOpen: false)
        let b = PublishedDevice(uid: "b", name: "B", channels: 2, isOpen: false)
        let c = PublishedDevice(uid: "c", name: "C", channels: 2, isOpen: false)
        var renamed = a
        renamed.name = "Renamed"
        renamed.isOpen = true
        var bigger = b
        bigger.channels = 8
        let new = PublishedDevice(uid: "d", name: "D", channels: 2, isOpen: false)
        #expect(Engine.doomed(published: [a, b, c], wanted: [renamed, bigger, new]) == ["b", "c"])
        #expect(Engine.doomed(published: [], wanted: [a]).isEmpty)
        #expect(Engine.doomed(published: [a], wanted: [a]).isEmpty)
    }

    @Test func aDeviceShowsWhatTheDriverWasToldOnlyWhenItIsSo() {
        let two = PublishedDevice(uid: "a", name: "A", channels: 2, isOpen: false).asDevice
        let dead = DeviceInfo(
            uid: "a", name: "A", transport: .virtual, outputChannels: 2, inputChannels: 2,
            sampleRate: 48_000, hasHardwareOutputVolume: false, hasHardwareInputVolume: false, isAlive: false
        )
        #expect(Engine.shows(two, channels: 2))
        #expect(!Engine.shows(two, channels: 8))
        #expect(!Engine.shows(nil, channels: 2))
        #expect(!Engine.shows(dead, channels: 2))
        #expect(Engine.shows(nil, channels: nil))
        #expect(Engine.shows(dead, channels: nil))
        #expect(!Engine.shows(two, channels: nil))
    }

    @Test func aSessionTouchesTheDeviceItPlaysToRepeatsOrReads() {
        let x: Set<DeviceUID> = ["x"]
        #expect(appSpec(on: "x").touches(x))
        #expect(!appSpec(on: "dell").touches(x))
        let mirror = SessionSpec(kind: .mirror, deviceUID: "dell", sampleRate: 48_000, gain: 1, sourceUID: "x")
        #expect(mirror.touches(x))
        let routing = SessionSpec.Routing(sourceID: "input:x", inputUID: "x", deviceChannels: 2, routes: [1, 2], mutes: false)
        let feed = SessionSpec(kind: .feed, deviceUID: "y", sampleRate: 48_000, gain: 1, routing: routing)
        #expect(feed.touches(x))
        #expect(!feed.touches(["z"]))
    }
}
