@testable import AudioEngine
import Foundation
import Testing

/// The watchdog's bookkeeping, with a fixed policy so that these tests do not
/// depend on the thresholds the owner picks.
@Suite struct WatchdogTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()
    let audioRunning = Flag(true)
    /// Where other apps are playing while `audioRunning` is set.
    let audioDevices = Devices(["dell"])

    /// Which processes are playing, and where, besides "some other app".
    let playing = Playing()

    final class Playing: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [Int32: Set<DeviceUID>] = [:]
        var all: [Int32: Set<DeviceUID>] { lock.withLock { value } }
        func set(_ newValue: [Int32: Set<DeviceUID>]) { lock.withLock { value = newValue } }
    }

    final class Devices: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Set<DeviceUID>
        init(_ value: Set<DeviceUID>) { self.value = value }
        var all: Set<DeviceUID> { lock.withLock { value } }
        func set(_ newValue: Set<DeviceUID>) { lock.withLock { value = newValue } }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ value: Bool) { self.value = value }
        var isSet: Bool { lock.withLock { value } }
        func set(_ newValue: Bool) { lock.withLock { value = newValue } }
    }

    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [WatchdogObservation] = []
        var all: [WatchdogObservation] { lock.withLock { entries } }
        func add(_ entry: WatchdogObservation) { lock.withLock { entries.append(entry) } }
    }

    static let testPolicy: @Sendable (WatchdogObservation) -> WatchdogAction = { observation in
        if observation.rebuildsInLastMinute >= 3 { return .quarantine }
        return observation.secondsSinceCallbacksAdvanced > 1 ? .rebuild : .none
    }

    private func make(
        _ specs: [SessionSpec] = [deviceVolumeSpec()],
        policy: @escaping @Sendable (WatchdogObservation) -> WatchdogAction = testPolicy
    ) async -> (Reconciler, Watchdog) {
        let reconciler = Reconciler(builder: builder, now: { [clock] in clock.now })
        await reconciler.reconcile(specs)
        let watchdog = Watchdog(
            reconciler: reconciler,
            facts: { [audioRunning, audioDevices, playing] in
                guard audioRunning.isSet else { return PlaybackFacts(playing: [:]) }
                var facts = playing.all
                // "Some other app" playing to each of the devices.
                facts[9_999] = audioDevices.all
                return PlaybackFacts(playing: facts)
            },
            now: { [clock] in clock.now },
            policy: policy
        )
        return (reconciler, watchdog)
    }

    @Test func stalledFakeSessionIsRebuiltOnce() async {
        let (_, watchdog) = await make()
        await watchdog.tick()
        clock.advance(by: .seconds(2))
        await watchdog.tick()
        #expect(builder.makeCount == 2)
        await watchdog.tick()                       // the fresh session gets a fresh grace period
        #expect(builder.makeCount == 2)
    }

    @Test func advancingCallbacksKeepTheSessionAlive() async {
        let (_, watchdog) = await make()
        for count in 1...10 {
            builder.sessions[0].report(callbacks: UInt64(count) * 100, inputPeak: 0.2)
            clock.advance(by: .milliseconds(500))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 1)
    }

    @Test func noCallbacksWhileNothingPlaysIsNotAStall() async {
        // With tap auto-start, IO legitimately idles until something plays.
        audioRunning.set(false)
        let (_, watchdog) = await make()
        for _ in 1...10 {
            clock.advance(by: .seconds(2))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 1)
    }

    @Test func silenceIsMeasuredOnlyWhileAudioIsExpected() async {
        let log = Log()
        let (_, watchdog) = await make(policy: { log.add($0); return .none })
        builder.sessions[0].report(callbacks: 1, inputPeak: 0)
        await watchdog.tick()
        clock.advance(by: .seconds(3))
        builder.sessions[0].report(callbacks: 2, inputPeak: 0)
        await watchdog.tick()
        #expect(log.all.last?.secondsSilentWhileAudioExpected == 3)

        audioRunning.set(false)
        clock.advance(by: .seconds(3))
        builder.sessions[0].report(callbacks: 3, inputPeak: 0)
        await watchdog.tick()
        #expect(log.all.last?.secondsSilentWhileAudioExpected == 0)
    }

    @Test func repeatedStallsEndInQuarantine() async {
        let (reconciler, watchdog) = await make()
        await watchdog.tick()
        for _ in 1...4 {
            clock.advance(by: .seconds(2))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 4)             // the original and three rebuilds
        guard case .quarantined = await reconciler.status(of: deviceVolumeSpec().identity) else {
            Issue.record("expected quarantine")
            return
        }
        #expect(await reconciler.running.isEmpty)
    }

    /// A session on an idle device makes no callbacks; another app playing to
    /// some other device must not make that look like a stall.
    @Test func audioOnAnotherDeviceIsNotAStall() async {
        audioDevices.set(["builtin"])
        let (_, watchdog) = await make()
        await watchdog.tick()
        for _ in 1...6 {
            clock.advance(by: .seconds(1))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
    }

    @Test func reportsWhatItRebuiltInTheLastTick() async {
        let (_, watchdog) = await make()
        await watchdog.tick()
        #expect(await watchdog.rebuiltInLastTick.isEmpty)
        clock.advance(by: .seconds(2))
        await watchdog.tick()
        #expect(await watchdog.rebuiltInLastTick == [deviceVolumeSpec().identity])
        await watchdog.tick()
        #expect(await watchdog.rebuiltInLastTick.isEmpty)
    }

    /// Silent ticks with the callback running, one per second.
    private func silence(_ watchdog: Watchdog, from start: Int, through end: Int, sound: Set<Int> = []) async -> [Int] {
        var rebuiltAt: [Int] = []
        for second in start...end {
            clock.advance(by: .seconds(1))
            builder.sessions.last?.report(callbacks: UInt64(second * 90), inputPeak: sound.contains(second) ? 0.1 : 0)
            await watchdog.tick()
            if await !watchdog.rebuiltInLastTick.isEmpty { rebuiltAt.append(second) }
        }
        return rebuiltAt
    }

    @Test func lastingSilenceIsRebuiltLessAndLessOften() async {
        let (_, watchdog) = await make(policy: WatchdogPolicy.action(for:))
        await watchdog.tick()
        let rebuiltAt = await silence(watchdog, from: 1, through: 200)
        // After 5 s, then a minute later, then two minutes after that.
        #expect(rebuiltAt == [6, 66, 186])
    }

    @Test func aSessionThatHasCapturedSoundIsRebuiltOnceThenEveryHalfHour() async {
        let (_, watchdog) = await make(policy: WatchdogPolicy.action(for:))
        await watchdog.tick()
        let rebuiltAt = await silence(watchdog, from: 1, through: 4_400, sound: [100])
        #expect(rebuiltAt == [6, 66, 701, 2_501, 4_301])
    }

    /// Music with a pause every few minutes: what used to rebuild all day.
    @Test func pausesBetweenSoundsRebuildNothing() async {
        let (_, watchdog) = await make(policy: WatchdogPolicy.action(for:))
        await watchdog.tick()
        let sounds = Set((1...3_600).filter { $0 % 300 < 120 })
        #expect(await silence(watchdog, from: 1, through: 3_600, sound: sounds).isEmpty)
    }

    /// A permission taken away while running looks like lasting silence.
    @Test func lastingSilenceAfterSoundAsksForOnePermissionCheck() async {
        let (_, watchdog) = await make(policy: WatchdogPolicy.action(for:))
        await watchdog.tick()
        var asked: [Int] = []
        for second in 1...120 {
            _ = await silence(watchdog, from: second, through: second, sound: [1, 60])
            if await watchdog.wantsPermissionCheck { asked.append(second) }
        }
        #expect(asked == [32, 91])
    }

    /// A refused tap runs and delivers silence; it does not stall.
    @Test func aStallAsksForNoPermissionCheck() async {
        let (_, watchdog) = await make()
        await watchdog.tick()
        clock.advance(by: .seconds(2))
        await watchdog.tick()
        #expect(await watchdog.actedInLastTick)
        #expect(await !watchdog.wantsPermissionCheck)
    }

    /// Hours asleep are not hours of silence.
    @Test func startingOverForgetsHowLongItHasBeen() async {
        let (_, watchdog) = await make()
        await watchdog.tick()
        clock.advance(by: .seconds(30_000))
        await watchdog.startOver()
        await watchdog.tick()
        #expect(builder.makeCount == 1)
    }

    // MARK: What each kind of session should be hearing

    @Test func anOutputSessionExpectsAudioFromAnyAppItStillTaps() {
        let facts = PlaybackFacts(playing: [10: ["dell"], 20: ["builtin"]])
        #expect(facts.audioExpected(for: deviceVolumeSpec("dell")))
        #expect(!facts.audioExpected(for: deviceVolumeSpec("dell", leavingOut: [10])))
        #expect(facts.audioExpected(for: deviceVolumeSpec("builtin", leavingOut: [10])))
        #expect(!PlaybackFacts(playing: [:]).audioExpected(for: deviceVolumeSpec("dell")))
    }

    @Test func anAppStripExpectsAudioOnlyWhileItsAppPlays() {
        let facts = PlaybackFacts(playing: [11: ["dell"]])
        #expect(facts.audioExpected(for: appSpec(processes: [10, 11])))
        #expect(!facts.audioExpected(for: appSpec(processes: [10])))
    }

    @Test func aMeterSessionIsNeverExpectedToHearAnything() {
        #expect(!PlaybackFacts(playing: [10: ["dell"]]).audioExpected(for: meterSpec(processes: [10])))
    }

    @Test func factsLeaveOutProcessesThatAreNotPlayingAndOurOwn() {
        let facts = PlaybackFacts(processes: [
            audioProcess(1, "own", playing: true, devices: ["dell"]),
            audioProcess(10, "a", playing: true, devices: ["dell"]),
            audioProcess(11, "b", playing: false, devices: ["dell"]),
        ], ownPID: 1)
        #expect(facts.playing == [10: ["dell"]])
    }

    /// The app is quiet: its strip makes no callbacks, and that is healthy,
    /// whatever else is playing to the same device.
    @Test func anIdleAppStripIsNotAStall() async {
        let (_, watchdog) = await make([appSpec(processes: [10])])
        await watchdog.tick()
        for _ in 1...6 {
            clock.advance(by: .seconds(1))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 1)
    }

    @Test func aStalledStripOfAPlayingAppIsRebuilt() async {
        playing.set([10: ["dell"]])
        let (_, watchdog) = await make([appSpec(processes: [10])])
        await watchdog.tick()
        clock.advance(by: .seconds(2))
        await watchdog.tick()
        #expect(builder.makeCount == 2)
    }

    @Test func aSilentMeterSessionIsNeverRebuilt() async {
        playing.set([10: ["dell"]])
        let (_, watchdog) = await make([meterSpec(processes: [10])])
        await watchdog.tick()
        for _ in 1...6 {
            clock.advance(by: .seconds(2))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 1)
    }

    /// Everything that plays to the output has a strip of its own, so the
    /// output's own tap hears nothing, and rightly.
    @Test func anOutputWhoseOnlyAudioIsStrippedIsNotAStall() async {
        audioRunning.set(true)
        audioDevices.set([])
        playing.set([10: ["dell"]])
        let (_, watchdog) = await make([appSpec(processes: [10]), deviceVolumeSpec(leavingOut: [10])])
        for count in 1...6 {
            builder.sessions[0].report(callbacks: UInt64(count), inputPeak: 0.2)
            clock.advance(by: .seconds(1))
            await watchdog.tick()
        }
        #expect(builder.makeCount == 2)
    }
}
