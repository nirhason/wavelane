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

    /// A new rate or device makes a new session. The old one keeps working
    /// until the new one runs: stopped first, everything it turned down
    /// would play at full level for as long as the new one takes to start.
    @Test func anIdentityChangeBuildsTheNewSessionBeforeStoppingTheOld() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(rate: 48_000)])
        builder.events.clear()
        await reconciler.reconcile([deviceVolumeSpec(rate: 44_100)])
        #expect(builder.events.all == ["start deviceVolume:dell []", "stop deviceVolume:dell"])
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

    @Test func forgettingFailuresClearsQuarantine() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        await reconciler.forgetFailures()
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .recovering)

        builder.failWith(nil)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    /// The quarantine used to last until the app was started again, and all
    /// the while the output played at full level.
    @Test func aQuarantineEndsByItselfAndWaitsLongerEachTime() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...3 {
            await reconciler.reconcile([deviceVolumeSpec()])
            clock.advance(by: .seconds(5))
        }
        #expect(builder.makeCount == 3)
        #expect(await !reconciler.quarantineIsOver)
        clock.advance(by: Reconciler.firstQuarantine)
        #expect(await reconciler.quarantineIsOver)
        // One try, and since that fails, quarantine again at once.
        for _ in 1...3 { await reconciler.reconcile([deviceVolumeSpec()]) }
        #expect(builder.makeCount == 4)
        clock.advance(by: Reconciler.firstQuarantine)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.makeCount == 4)
        builder.failWith(nil)
        clock.advance(by: Reconciler.firstQuarantine)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func aChangeOfDevicesEndsAQuarantine() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.quarantine(identity: deviceVolumeSpec().identity, reason: "test")
        await reconciler.forgetFailures()
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    /// The first answer to a change may come while a device is still getting
    /// ready. That must not use up an attempt, or make the next one wait.
    @Test func aFailedFirstTryCountsForNothing() async {
        let reconciler = makeReconciler()
        builder.failWith(SessionError.unsupportedFormat("test"))
        for _ in 1...5 { await reconciler.reconcile([deviceVolumeSpec()], firstTry: true) }
        #expect(builder.makeCount == 5)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .recovering)
        builder.failWith(nil)
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
    }

    @Test func aRebuildThatFailsCanKeepTheOldSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        builder.failWith(SessionError.unsupportedFormat("test"))
        await reconciler.rebuild(identity: deviceVolumeSpec().identity, keepingOldOnFailure: true)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await reconciler.status(of: deviceVolumeSpec().identity) == .running)
        await reconciler.rebuild(identity: deviceVolumeSpec().identity)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await reconciler.running.isEmpty)
    }

    @Test func rebuildBuildsTheSameSpecWithItsLatestGainThenStopsTheOldSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(gain: 0.5)])
        await reconciler.reconcile([deviceVolumeSpec(gain: 0.25)])
        builder.events.clear()
        await reconciler.rebuild(identity: deviceVolumeSpec().identity)
        #expect(builder.events.all == ["start deviceVolume:dell []", "stop deviceVolume:dell"])
        #expect(builder.makeCount == 2)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(builder.sessions[1].spec.gain == 0.25)
        #expect(await reconciler.running.count == 1)
    }

    /// The session was judged broken; it must not be left running beside
    /// nothing, holding its tap and muting what it no longer renders.
    @Test func aFailedRebuildStillStopsTheBrokenSession() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        builder.failWith(HALError(operation: "test", status: -1))
        await reconciler.rebuild(identity: deviceVolumeSpec().identity)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await reconciler.running.isEmpty)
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
    @Test func aRestartDropsTheOldSessionsWithoutTouchingThem() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        builder.simulateServiceRestart()
        await reconciler.abandonStale()
        #expect(builder.sessions[0].abandonCount == 1)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await reconciler.running.isEmpty)
    }

    /// Let go of without being stopped, it would mute and play for good.
    @Test func aSessionBuiltAfterTheRestartIsKept() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec("a")])
        builder.simulateServiceRestart()
        await reconciler.reconcile([deviceVolumeSpec("a"), deviceVolumeSpec("b")])
        await reconciler.abandonStale()
        #expect(builder.sessions.map(\.abandonCount) == [1, 0])
        #expect(await reconciler.running.map(\.spec.deviceUID) == ["b"])
    }

    /// In the middle of a change nothing is stopped unless something else
    /// has taken over: the output may be whole again in a moment.
    @Test func aFirstTryStopsOnlyWhatHasBeenReplaced() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec(rate: 48_000)])
        await reconciler.reconcile([], firstTry: true)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await reconciler.hasLeftovers)

        builder.failWith(SessionError.unsupportedFormat("settling"))
        await reconciler.reconcile([deviceVolumeSpec(rate: 44_100)], firstTry: true)
        #expect(builder.sessions[0].stopCount == 0)

        builder.failWith(nil)
        await reconciler.reconcile([deviceVolumeSpec(rate: 44_100)], firstTry: true)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await !reconciler.hasLeftovers)

        await reconciler.reconcile([])
        #expect(builder.sessions[1].stopCount == 1)
    }

    // MARK: App strips

    @Test func aNewHelperJoinsTheRunningStripWithoutARebuild() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(processes: [10])])
        await reconciler.reconcile([appSpec(processes: [10, 11])])
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].setProcessesCalls == [[10, 11]])
        #expect(builder.sessions[0].setGainCalls.isEmpty)
        #expect(builder.sessions[0].stopCount == 0)
        #expect(await reconciler.running.first?.spec.processes == [10, 11])
    }

    @Test func aGainAndAProcessChangeTogetherAreBothApplied() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(gain: 0.5, processes: [10])])
        await reconciler.reconcile([appSpec(gain: 0.25, processes: [11])])
        #expect(builder.makeCount == 1)
        #expect(builder.sessions[0].setGainCalls == [0.25])
        #expect(builder.sessions[0].setProcessesCalls == [[11]])
    }

    /// Overlap, never a gap: for an instant the app may be rendered twice at
    /// the output's quiet level, but it is never let through at full level.
    @Test func aStripIsRunningBeforeTheOutputLetsGoOfItsApp() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        builder.events.clear()
        // Whatever order the plan lists them in.
        await reconciler.reconcile([deviceVolumeSpec(leavingOut: [10]), appSpec()])
        #expect(builder.events.all == ["start app:music [10]", "processes deviceVolume:dell [10]"])
    }

    @Test func theOutputTakesAnAppBackBeforeItsStripStops() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        builder.events.clear()
        await reconciler.reconcile([deviceVolumeSpec()])
        #expect(builder.events.all == ["processes deviceVolume:dell []", "stop app:music"])
    }

    /// An app whose strip is not running would otherwise be let through at
    /// full level on an output the user has turned down.
    @Test func aStripThatCouldNotStartStaysInTheOutputsTap() async {
        let reconciler = makeReconciler()
        builder.fail(kinds: [.app])
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        #expect(await reconciler.running.map(\.spec.kind) == [.deviceVolume])
        #expect(await reconciler.running.first?.spec.processes == [])

        // Once the strip does start, the output lets go.
        builder.fail(kinds: [])
        clock.advance(by: .seconds(2))
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        #expect(await reconciler.running.map(\.spec.kind) == [.deviceVolume, .app])
        #expect(await reconciler.running.first?.spec.processes == [10])
    }

    /// An app sent to another output is left out of the tap of the output
    /// it plays to. If its strip on the other output cannot start, nothing
    /// is turning it down, so it has to go back into that tap.
    @Test func aStripOnAnotherOutputThatCouldNotStartStaysInTheOutputsTap() async {
        let reconciler = makeReconciler()
        builder.fail(kinds: [.app])
        await reconciler.reconcile([appSpec(on: "builtin"), deviceVolumeSpec(leavingOut: [10])])
        #expect(await reconciler.running.map(\.spec.kind) == [.deviceVolume])
        #expect(await reconciler.running.first?.spec.processes == [])

        builder.fail(kinds: [])
        clock.advance(by: .seconds(2))
        await reconciler.reconcile([appSpec(on: "builtin"), deviceVolumeSpec(leavingOut: [10])])
        #expect(await reconciler.running.first?.spec.processes == [10])
    }

    @Test func aQuarantinedStripGoesBackIntoTheOutputsTap() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        builder.events.clear()
        await reconciler.quarantine(identity: appSpec().identity, reason: "test")
        #expect(builder.events.all == ["processes deviceVolume:dell []", "stop app:music"])
    }

    @Test func aFailedRebuildOfAStripGoesBackIntoTheOutputsTap() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        builder.fail(kinds: [.app])
        await reconciler.rebuild(identity: appSpec().identity)
        #expect(await reconciler.running.map(\.spec.processes) == [[]])
    }

    /// The old strip goes only once the new one runs. For an instant the
    /// app may be heard on both outputs; stopped first, a muted app would
    /// be heard at full level until its new strip had started.
    @Test func aStripThatMovesDeviceIsReplacedWithoutLettingTheAppThrough() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(on: "dell")])
        builder.events.clear()
        await reconciler.reconcile([appSpec(on: "builtin")])
        #expect(builder.events.all == ["start app:music [10]", "stop app:music"])
        #expect(await reconciler.running.map(\.spec.deviceUID) == ["builtin"])
    }

    /// With several strips to build, each app is doubled only for as long as
    /// its own strip takes, not until the last of them is up.
    @Test func theOutputLetsGoOfEachAppAsSoonAsItsStripRuns() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        builder.events.clear()
        await reconciler.reconcile([
            appSpec("a", processes: [10]), appSpec("b", processes: [20]), deviceVolumeSpec(leavingOut: [10, 20]),
        ])
        #expect(builder.events.all == [
            "start app:a [10]", "processes deviceVolume:dell [10]",
            "start app:b [20]", "processes deviceVolume:dell [10, 20]",
        ])
    }

    /// Whichever of the two was built first.
    @Test func aNewHelperIsTakenByTheStripBeforeTheOutputLetsGoOfIt() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([deviceVolumeSpec()])
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        builder.events.clear()
        await reconciler.reconcile([appSpec(processes: [10, 11]), deviceVolumeSpec(leavingOut: [10, 11])])
        #expect(builder.events.all == ["processes app:music [10, 11]", "processes deviceVolume:dell [10, 11]"])
    }

    /// While a strip is being rebuilt its app stays where it is: the output
    /// takes it back only if the rebuild fails.
    @Test func rebuildingAStripDoesNotPassItsAppBackAndForth() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([appSpec(), deviceVolumeSpec(leavingOut: [10])])
        builder.events.clear()
        await reconciler.rebuild(identity: appSpec().identity)
        #expect(builder.events.all == ["start app:music [10]", "stop app:music"])
    }

    @Test func aMeterAndAStripOfOneAppAreDifferentSessions() async {
        let reconciler = makeReconciler()
        await reconciler.reconcile([meterSpec()])
        await reconciler.reconcile([appSpec()])
        #expect(builder.makeCount == 2)
        #expect(builder.sessions[0].stopCount == 1)
        #expect(await reconciler.running.map(\.spec.kind) == [.app])
    }
}
