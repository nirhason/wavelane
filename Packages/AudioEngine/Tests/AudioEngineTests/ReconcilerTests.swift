@testable import AudioEngine
import Testing

@Suite struct ReconcilerTests {
    let builder = FakeSessionBuilder()
    let clock = FakeClock()

    private func makeReconciler() -> Reconciler {
        Reconciler(builder: builder, now: { [clock] in clock.now })
    }

    @Test func newSpecBuildsOneSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 1)
        #expect(await reconciler.running.count == 1)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func equalSpecDoesNothing() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].setGainCalls.isEmpty)
        #expect(builder.sessions[0].stopCount == 0)
    }

    @Test func gainOnlyChangeUpdatesLiveSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(gain: 1)])
        for step in 1...20 {
            await reconciler.reconcile([deviceVolumeSpec(gain: Float(step) / 40)])
        }
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].setGainCalls.count == 20)
        #expect(builder.sessions[0].setGainCalls.last == 0.5)
        #expect(builder.sessions[0].stopCount == 0)
    }

    @Test func identityChangeStopsOldThenBuildsNew() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(rate: 48_000)])
        await reconciler.reconcile([deviceVolumeSpec(rate: 44_100)])
        #expect(builder.makeCount == 2)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(builder.sessions[1].stopCount == 0)
        #expect(await reconciler.running.map(\.spec.sampleRate) == [44_100])
    }

    @Test func removedSpecStopsSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.reconcile([])
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await reconciler.running.isEmpty)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .inactive)
    }

    @Test func buildFailureIsReportedAndRetriedNextTime() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.deviceNotFound("dell"))
        let failures = await reconciler.reconcile([deviceVolumeSpec()])
        #expect(failures.count == 1)
        #expect(failures.first?.error as? SessionError == .deviceNotFound("dell"))
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .recovering)

        builder.failWith(nil)
        clock.advance(by: .seconds(1))
        #expect(await reconciler.reconcile([deviceVolumeSpec()]).isEmpty)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func threeBuildFailuresInSixtySecondsQuarantine() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        #expect(builder.makeCount == 3)
        guard case .quarantined = await reconciler.status(of: deviceVolumeSpec().identity) else {
            Issue.record("expected quarantine")
            return
        }
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 3)
    }

    @Test func failuresMoreThanSixtySecondsApartDoNotQuarantine() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...5 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(61))
        }
        #expect(builder.makeCount == 5)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .recovering)
    }

    @Test func stopAllClearsQuarantine() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        await reconciler.stopAll()
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .inactive)

        builder.failWith(nil)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func stopAllStopsEverySession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec("a"), deviceVolumeSpec("b")])
        await reconciler.stopAll()
        #expect(builder.sessions.map(\.stopCount) == [1, 1])
        #expect(await reconciler.running.isEmpty)
    }

    @Test func rebuildStopsThenBuildsTheSameSpecWithItsLatestGain() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(gain: 0.5)])
        await reconciler.reconcile([deviceVolumeSpec(gain: 0.25)])
        await reconciler.rebuild(identity: deviceVolumeSpec().identity)
        #expect(builder.makeCount == 2)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(builder.sessions[1].spec.gain == 0.25)
    }

    @Test func successfulManualRebuildClearsQuarantine() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        builder.failWith(nil)
        await reconciler.rebuild(identity: deviceVolumeSpec().identity)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func quarantineStopsTheSessionAndKeepsItDown() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.quarantine(identity: deviceVolumeSpec().identity, reason: "stopped responding")
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .quarantined(reason: "stopped responding"))
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 1)
    }

    /// Without a pause, anything that fails for one second (a display still
    /// waking, say) would use up all three attempts and be quarantined.
    @Test func aFailedBuildWaitsBeforeTheNextAttempt() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 { await reconciler.reconcile([deviceVolumeSpec()]) }
        #expect(builder.makeCount == 1)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .recovering)

        clock.advance(by: .seconds(1))
        for _ in 1...3 { await reconciler.reconcile([deviceVolumeSpec()]) }
        #expect(builder.makeCount == 2)

        clock.advance(by: .seconds(2))
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 2)
        clock.advance(by: .seconds(1))
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 3)
        guard case .quarantined = await reconciler.status(of: deviceVolumeSpec().identity) else {
            Issue.record("expected quarantine")
            return
        }
    }

    /// Unplugging the device, or setting it back to full level, and coming
    /// back is a fresh start.
    @Test func anIdentityThatLeftThePlanStartsFresh() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        await reconciler.reconcile([])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .inactive)
        builder.failWith(nil)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    /// After the audio service restarted, the object IDs a session holds are
    /// stale and may name someone else's objects: drop them, call nothing.
    @Test func abandonAllDropsSessionsWithoutTouchingThem() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.abandonAll()
        #expect(builder.sessions[0].abandonCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await reconciler.running.isEmpty)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .inactive)
    }
}
