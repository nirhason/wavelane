import AudioEngine
import Testing

/// These pin only what any sane policy does. The thresholds are the owner's.
@Suite struct WatchdogPolicyTests {
    private func action(_ stalled: Double, _ silent: Double, _ rebuilds: Int) -> WatchdogAction {
        WatchdogPolicy.action(for: WatchdogObservation(
            secondsSinceCallbacksAdvanced: stalled,
            secondsSilentWhileAudioExpected: silent,
            rebuildsInLastMinute: rebuilds
        ))
    }

    @Test func healthySessionIsLeftAlone() { #expect(action(0.1, 0, 0) == .none) }
    @Test func longStallTriggersRebuild() { #expect(action(5, 0, 0) == .rebuild) }
    @Test func longSilenceWhileAudioExpectedTriggersRebuild() { #expect(action(0.1, 10, 0) == .rebuild) }
    @Test func briefSilenceIsLeftAlone() { #expect(action(0.1, 0.3, 0) == .none) }
    @Test func repeatedRebuildsQuarantine() { #expect(action(5, 0, 3) == .quarantine) }

    /// The design's rule for silence is "one rebuild, then back off": silence
    /// is often legitimate, so it must not rebuild again right after one.
    @Test func silenceRightAfterARebuildIsLeftAlone() { #expect(action(0.1, 10, 1) == .none) }

    // The chosen thresholds: stall over 1 s; silence over 5 s, once.

    @Test func stallThresholdIsOneSecond() {
        #expect(action(0.9, 0, 0) == .none)
        #expect(action(1.5, 0, 0) == .rebuild)
    }

    @Test func aStallIsRebuiltUntilTheThirdRebuild() {
        #expect(action(1.5, 0, 1) == .rebuild)
        #expect(action(1.5, 0, 2) == .rebuild)
        #expect(action(1.5, 0, 3) == .quarantine)
    }

    /// The gap between two songs must never trigger a rebuild: the next song
    /// would start right into it.
    @Test func aGapBetweenSongsIsLeftAlone() {
        #expect(action(0.1, 3, 0) == .none)
        #expect(action(0.1, 4.9, 0) == .none)
        #expect(action(0.1, 6, 0) == .rebuild)
    }

    /// Found 2026-12-10: an app that keeps its audio open while silent got
    /// the session rebuilt every minute, for as long as it stayed silent.
    @Test func silenceARebuildDidNotCureIsRetriedLessAndLessOften() {
        func silent(rebuildsSinceSound: Int, for seconds: Double) -> WatchdogAction {
            WatchdogPolicy.action(for: WatchdogObservation(
                secondsSinceCallbacksAdvanced: 0.1, secondsSilentWhileAudioExpected: seconds,
                rebuildsInLastMinute: 0, rebuildsSinceSound: rebuildsSinceSound, secondsSinceLastRebuild: seconds
            ))
        }
        #expect(silent(rebuildsSinceSound: 0, for: 6) == .rebuild)
        #expect(silent(rebuildsSinceSound: 1, for: 59) == .none)
        #expect(silent(rebuildsSinceSound: 1, for: 61) == .rebuild)
        #expect(silent(rebuildsSinceSound: 2, for: 61) == .none)
        #expect(silent(rebuildsSinceSound: 2, for: 121) == .rebuild)
        #expect(silent(rebuildsSinceSound: 3, for: 239) == .none)
        #expect(silent(rebuildsSinceSound: 3, for: 241) == .rebuild)
        // Never given up on, but never more often than every half hour.
        #expect(silent(rebuildsSinceSound: 12, for: 1799) == .none)
        #expect(silent(rebuildsSinceSound: 12, for: 1801) == .rebuild)
    }

    /// Found 2026-12-16: 49 rebuilds in five hours, one at every pause.
    @Test func aSessionThatHasCapturedSoundIsLeftAloneMuchLonger() {
        func silent(for seconds: Double) -> WatchdogAction {
            WatchdogPolicy.action(for: WatchdogObservation(
                secondsSinceCallbacksAdvanced: 0.1, secondsSilentWhileAudioExpected: seconds,
                rebuildsInLastMinute: 0, hasCapturedSound: true
            ))
        }
        #expect(silent(for: 6) == .none)
        #expect(silent(for: 599) == .none)
        #expect(silent(for: 601) == .rebuild)
    }

    /// A stall is a fault whatever the session did before.
    @Test func aStallIsRebuiltAlsoAfterSound() {
        #expect(WatchdogPolicy.action(for: WatchdogObservation(
            secondsSinceCallbacksAdvanced: 2, secondsSilentWhileAudioExpected: 2,
            rebuildsInLastMinute: 0, hasCapturedSound: true
        )) == .rebuild)
    }

    @Test func silenceAloneNeverQuarantines() {
        #expect(action(0.1, 600, 3) == .none)
    }
}
