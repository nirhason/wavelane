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
}
