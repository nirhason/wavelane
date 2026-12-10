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
        policy: @escaping @Sendable (WatchdogObservation) -> WatchdogAction = testPolicy
    ) async -> (Reconciler, Watchdog) {
        let reconciler = Reconciler(builder: builder, now: { [clock] in clock.now })
        await reconciler.reconcile([deviceVolumeSpec()])
        let watchdog = Watchdog(
            reconciler: reconciler,
            audioDevices: { [audioRunning, audioDevices] in audioRunning.isSet ? audioDevices.all : [] },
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

    @Test func capturedSoundStartsTheSilenceCountAgain() async {
        let (_, watchdog) = await make(policy: WatchdogPolicy.action(for:))
        await watchdog.tick()
        let rebuiltAt = await silence(watchdog, from: 1, through: 140, sound: [100])
        // Without the sound at 100 the third rebuild would wait until 186.
        #expect(rebuiltAt == [6, 66, 126])
    }
}
