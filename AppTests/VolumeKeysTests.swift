import AppKit
import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

@MainActor @Suite struct VolumeKeysTests {
    private func device(_ uid: String, hardware: Bool) -> DeviceInfo {
        DeviceInfo(uid: uid, name: uid.uppercased(), transport: .usb, outputChannels: 2, inputChannels: 0, sampleRate: 48_000,
                   hasHardwareOutputVolume: hardware, hasHardwareInputVolume: false, isAlive: true)
    }

    private func app(
        _ id: String, volume: Float = 1, playing: Bool = true, present: Bool = true, hidden: Bool = false,
        exclusion: ExclusionReason? = nil, status: SessionStatus = .inactive, output: DeviceUID? = nil
    ) -> AppState {
        AppState(id: id, name: id, mainPID: 0, volume: volume, muted: false, pinned: false, hidden: hidden,
                 exclusion: exclusion, isPlaying: playing, isPresent: present, status: status,
                 isControllable: true, outputDeviceUID: output)
    }

    private func snapshot(_ apps: [AppState], permission: CapturePermission = .granted) -> EngineSnapshot {
        var result = EngineSnapshot(
            devices: [device("dell", hardware: false), device("dac", hardware: true), device("tv", hardware: false)],
            output: EndpointState(deviceUID: "dell", level: 0.5, muted: false, control: .software),
            input: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
            systemOutputUID: nil, capturePermission: permission, softwareVolumeStatus: .running,
            superVolumeKeysEnabled: true, apps: apps
        )
        result.outputVolumes = [
            EndpointState(deviceUID: "dell", level: 0.5, muted: false, control: .software),
            EndpointState(deviceUID: "dac", level: 0.3, muted: false, control: .hardware),
            EndpointState(deviceUID: "tv", level: 1, muted: false, control: .software),
        ]
        return result
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "VolumeKeysTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func aChoiceEndsWithTheDisplayUnlessItIsToStay() {
        let keys = VolumeKeys()
        let now = snapshot([app("music")])
        #expect(keys.target(in: now) == .mainOutput)
        keys.choose(.app("music"))
        #expect(keys.target(in: now) == .app("music"))
        keys.displayClosed()
        #expect(keys.target(in: now) == .mainOutput)

        keys.staysWithLast = true
        keys.choose(.output("dac"))
        keys.displayClosed()
        #expect(keys.target(in: now) == .output("dac"))
        keys.staysWithLast = false
        #expect(keys.target(in: now) == .mainOutput)
    }

    @Test func theLastChoiceIsThereAfterAnotherLaunch() throws {
        try withDefaults { defaults in
            let keys = VolumeKeys(defaults: defaults)
            #expect(!keys.staysWithLast)
            keys.staysWithLast = true
            keys.choose(.app("music"))
            let later = VolumeKeys(defaults: defaults)
            #expect(later.staysWithLast)
            #expect(later.chosen == .app("music"))
        }
    }

    /// Headphones that were unplugged, an app that quit: the keys still work.
    @Test func whatIsGoneGivesTheKeysBackUntilItReturns() {
        let keys = VolumeKeys()
        keys.staysWithLast = true
        keys.choose(.app("music"))
        #expect(keys.target(in: snapshot([])) == .mainOutput)
        #expect(keys.target(in: snapshot([app("music", present: false)])) == .mainOutput)
        #expect(keys.target(in: snapshot([app("music", playing: false)])) == .app("music"))
        keys.choose(.output("gone"))
        #expect(keys.target(in: snapshot([])) == .mainOutput)
        // The output in use is the main one, by whatever name it was chosen.
        keys.choose(.output("dell"))
        #expect(keys.target(in: snapshot([])) == .mainOutput)
    }

    /// An output in software volume is turned down only for the apps that
    /// were sent to it, so without one a press would do nothing.
    @Test func onlyOutputsThatAnswerAreOffered() {
        #expect(VolumeKeys.outputs(in: snapshot([])) == [.mainOutput, .output("dac")])
        #expect(VolumeKeys.outputs(in: snapshot([app("music", output: "tv")])) == [.mainOutput, .output("dac"), .output("tv")])
        #expect(VolumeKeys.outputs(in: snapshot([app("music", output: "tv")], permission: .denied)) == [.mainOutput, .output("dac")])
    }

    @Test func onlyAppsThatPlayAndAnswerAreOffered() {
        let now = snapshot([
            app("music"), app("paused", playing: false), app("zoom", exclusion: .conferencing), app("hidden", hidden: true),
            app("broken", status: .quarantined(reason: "x")),
        ])
        #expect(VolumeKeys.apps(in: now, chosen: .mainOutput).map(\.id) == ["music"])
        #expect(VolumeKeys.apps(in: now, chosen: .app("paused")).map(\.id) == ["music", "paused"])
        #expect(VolumeKeys.apps(in: snapshot([app("music")], permission: .denied), chosen: .mainOutput).isEmpty)
    }

    @Test func theKeysStopAtAHundredPercent() {
        #expect(VolumeKeys.stepped(0.5, by: 1, fine: false) == 0.5625)
        #expect(VolumeKeys.stepped(0.99, by: 1, fine: false) == 1)
        #expect(VolumeKeys.stepped(1, by: 1, fine: false) == 1)
        #expect(VolumeKeys.stepped(0.02, by: -1, fine: false) == 0)
        // Boosted in the panel: not further up, and down through 100%.
        #expect(VolumeKeys.stepped(2.5, by: 1, fine: false) == 2.5)
        #expect(VolumeKeys.stepped(2.5, by: -1, fine: false) == 2.25)
        #expect(VolumeKeys.stepped(1.1, by: -1, fine: false) == 1)
    }

    @Test func eachTargetHasItsOwnCommands() {
        let now = snapshot([app("music", volume: 0.5)])
        #expect(MediaKeyPolicy.command(for: .volumeUp(fine: true), target: .output("dac"), in: now) == .stepVolume(of: "dac", 1, fine: true))
        #expect(MediaKeyPolicy.command(for: .mute, target: .output("dac"), in: now) == .toggleMute(of: "dac"))
        #expect(MediaKeyPolicy.command(for: .volumeDown(fine: false), target: .app("music"), in: now) == .setAppVolume("music", 0.4375))
        #expect(MediaKeyPolicy.command(for: .mute, target: .app("music"), in: now) == .setAppMuted("music", true))
        #expect(VolumeKeys.reading(of: .output("dac"), in: now) == VolumeKeyReading(name: "DAC", level: 0.3, muted: false))
    }

    @Test func switchingGoesRoundTheListBothWays() {
        let now = snapshot([app("music"), app("safari"), app("paused", playing: false)])
        var seen: [VolumeKeyTarget] = [.mainOutput]
        for _ in 0..<4 { seen.append(VolumeKeys.target(1, after: seen.last!, in: now)) }
        #expect(seen == [.mainOutput, .output("dac"), .app("music"), .app("safari"), .mainOutput])
        #expect(VolumeKeys.target(-1, after: .mainOutput, in: now) == .app("safari"))
        #expect(VolumeKeys.target(-1, after: .output("dac"), in: now) == .mainOutput)
        // Nothing else to choose: it stays.
        var alone = snapshot([])
        alone.outputVolumes = []
        #expect(VolumeKeys.target(1, after: .mainOutput, in: alone) == .mainOutput)
    }

    @Test func aChosenAppIsInTheListHoweverLongItIs() {
        let apps = (1...12).map { app("app\($0)") }
        let shown = VolumeKeys.apps(in: snapshot(apps), chosen: .app("app12")).map(\.id)
        #expect(shown.count == VolumeKeys.appLimit)
        #expect(shown.last == "app12")
    }

    @Test func switchingSendsNothingToTheEngine() {
        let now = snapshot([])
        #expect(MediaKeyPolicy.command(for: .nextTarget, in: now) == nil)
        var none = now
        none.output.control = .unavailable
        #expect(MediaKeyPolicy.shouldIntercept(none, action: .nextTarget))
        #expect(!MediaKeyPolicy.shouldIntercept(none, action: .volumeUp(fine: false)))
    }

    @Test func thePlayingAppIsTheOneInFrontOrTheOneThatStartedLast() {
        let keys = VolumeKeys()
        keys.notePlaying([app("music"), app("chrome", playing: false)])
        keys.notePlaying([app("chrome"), app("music")])
        #expect(keys.playing == ["music", "chrome"])
        let now = snapshot([app("chrome"), app("music"), app("notes", playing: false), app("call", exclusion: .conferencing)])
        func choose(_ order: [String], _ inFront: String?) -> String? {
            VolumeKeys.playingApp(in: now, startedLast: order, inFront: inFront)
        }
        #expect(choose(keys.playing, "notes") == "chrome")
        #expect(choose(keys.playing, "music") == "music")
        #expect(choose(["music", "call"], nil) == "music")
        #expect(choose([], "notes") == "notes")
        #expect(choose([], "finder") == nil)
    }

    @Test func aShortcutForThePlayingAppLeavesTheKeysWhereTheyAre() {
        let keys = VolumeKeys()
        keys.staysWithLast = true
        keys.choose(.output("dac"))
        let now = snapshot([app("music"), app("chrome")])
        keys.notePlaying([app("music")])
        #expect(keys.passToPlayingApp(in: now, inFront: nil))
        #expect(keys.target(in: now) == .app("music"))
        // Another app starts while the display is there: still the same one.
        keys.notePlaying([app("music"), app("chrome")])
        #expect(keys.passToPlayingApp(in: now, inFront: "chrome"))
        #expect(keys.target(in: now) == .app("music"))
        keys.displayClosed()
        #expect(keys.target(in: now) == .output("dac"))
        #expect(!keys.passToPlayingApp(in: snapshot([]), inFront: nil))
    }

    @Test func thePanelOpensWhateverTheSoundIsLike() {
        var now = snapshot([], permission: .denied)
        now.output.control = .unavailable
        now.safeMode = true
        #expect(MediaKeyPolicy.shouldIntercept(now, action: .togglePanel))
        #expect(!MediaKeyPolicy.shouldIntercept(now, action: .playingApp(.up)))
        #expect(MediaKeyPolicy.command(for: .togglePanel, in: now) == nil)
    }

    /// With our own volume not working, the keys still turn an app down.
    @Test func aChosenTargetTakesTheKeysWhateverTheOutputIs() {
        var now = snapshot([app("music")])
        now.output.control = .unavailable
        #expect(!MediaKeyPolicy.shouldIntercept(now))
        #expect(MediaKeyPolicy.shouldIntercept(now, target: .app("music")))
    }
}

/// Real clicks on the display, which never becomes the key window.
@MainActor @Suite struct VolumeDisplayClickTests {
    private func click(_ panel: NSPanel, above bottom: CGFloat) throws {
        let point = NSPoint(x: panel.frame.width / 2, y: bottom)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
    }

    private func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func aClickOpensTheListAndAnotherChooses() async throws {
        let model = MixerModel(backend: SampleEngine().backend)
        #expect(await wait { !model.snapshot.apps.isEmpty })
        let hud = VolumeHUD()
        hud.follow(model)
        hud.press(.volumeDown(fine: false))
        #expect(await wait { hud.panel?.isVisible == true })
        let panel = try #require(hud.panel)
        defer { panel.orderOut(nil) }
        #expect(!panel.isKeyWindow)
        let closedHeight = panel.frame.height
        let pillMiddle = Glass.shadowRoom + VolumeHUDView.size.height / 2

        try click(panel, above: pillMiddle)
        #expect(await wait { hud.state.isChoosing })
        #expect(panel.frame.height > closedHeight)

        // The list's last row, over the line about the shortcuts: the last
        // app that is playing.
        let wanted = try #require(VolumeKeys.apps(in: model.snapshot, chosen: .mainOutput).last)
        try click(panel, above: Glass.shadowRoom + VolumeHUDView.size.height + VolumeHUDView.listGap + 48)
        #expect(await wait { model.volumeKeys.chosen == .app(wanted.id) })
        #expect(!hud.state.isChoosing)
        #expect(await wait { panel.frame.height == closedHeight })

        // The next press is for the app, and leaves the output as it is.
        let output = model.snapshot.output
        hud.press(.volumeDown(fine: false))
        #expect(await wait { model.snapshot.apps.first { $0.id == wanted.id }?.volume ?? 9 < wanted.volume })
        #expect(model.snapshot.output == output)
    }

    @Test func aShortcutOpensTheListOnTheNextOneAndAKeyThenClosesIt() async throws {
        let model = MixerModel(backend: SampleEngine().backend)
        #expect(await wait { !model.snapshot.apps.isEmpty })
        let hud = VolumeHUD()
        hud.follow(model)
        defer { hud.panel?.orderOut(nil) }
        hud.press(.nextTarget)
        #expect(hud.state.isChoosing)
        #expect(model.volumeKeys.chosen == .output("speakers"))
        hud.press(.nextTarget)
        #expect(model.volumeKeys.chosen == .output("max"))
        hud.press(.volumeDown(fine: false))
        #expect(!hud.state.isChoosing)
        #expect(await wait { model.snapshot.outputVolumes.first { $0.deviceUID == "max" }?.level == 0.4375 })
    }

    @Test func theShortcutForThePlayingAppTurnsItAndNotTheOutput() async throws {
        let model = MixerModel(backend: SampleEngine().backend)
        #expect(await wait { !model.snapshot.apps.isEmpty })
        let hud = VolumeHUD()
        hud.follow(model)
        defer { hud.panel?.orderOut(nil) }
        let output = model.snapshot.output
        hud.press(.playingApp(.mute))
        let id = try #require(model.volumeKeys.passing)
        let before = try #require(model.snapshot.apps.first { $0.id == id })
        #expect(await wait { model.snapshot.apps.first { $0.id == id }?.muted == !before.muted })
        #expect(model.snapshot.output == output)
        hud.press(.volumeDown(fine: false))
        #expect(await wait { model.snapshot.output.level < output.level })
    }

    /// An engine that is held up must not carry out a heap of steps at once.
    @Test func pressesDoNotPileUpWhileTheEngineIsBusy() async {
        let sample = SampleEngine()
        let sent = Counter()
        var backend = sample.backend
        backend.apply = { command in
            if case .stepOutputLevel = command { await sent.add() }
            try? await Task.sleep(for: .milliseconds(400))
        }
        let model = MixerModel(backend: backend)
        #expect(await wait { !model.snapshot.apps.isEmpty })
        let hud = VolumeHUD()
        hud.follow(model)
        defer { hud.panel?.orderOut(nil) }
        for _ in 0..<40 { hud.press(.volumeUp(fine: false)) }
        try? await Task.sleep(for: .seconds(3))
        #expect(await sent.count == VolumeHUD.pressesThatWait)
    }
}

private actor Counter {
    private(set) var count = 0
    func add() { count += 1 }
}
