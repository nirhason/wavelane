import AudioEngine
@testable import MenuBarApp
import Testing

@MainActor @Suite struct MediaKeyTapTests {
    @Test func tapDisabledMeansKeysPassThrough() {
        let tap = MediaKeyTap(action: { _, _ in .mute }, shouldIntercept: { _ in true }, handle: { _ in })
        #expect(!tap.isActive)
        #expect(tap.verdict(for: .volumeUp(fine: false)) == false)
    }

    @Test func hardwareOutputMeansKeysPassThrough() {
        let tap = MediaKeyTap(action: { _, _ in .mute }, shouldIntercept: { _ in false }, handle: { _ in })
        #expect(tap.verdict(for: .volumeUp(fine: false), tapActive: true) == false)
    }

    @Test func softwareOutputWithAnActiveTapSwallowsVolumeKeys() {
        let tap = MediaKeyTap(action: { _, _ in .mute }, shouldIntercept: { _ in true }, handle: { _ in })
        #expect(tap.verdict(for: .volumeDown(fine: true), tapActive: true))
        #expect(tap.verdict(for: .mute, tapActive: true))
    }

    @Test func nonVolumeEventPassesThrough() {
        let tap = MediaKeyTap(action: { _, _ in .mute }, shouldIntercept: { _ in true }, handle: { _ in })
        #expect(tap.verdict(for: nil, tapActive: true) == false)
    }

    private func snapshot(
        control: VolumeControlKind, keysEnabled: Bool = true, permission: CapturePermission = .granted,
        status: SessionStatus = .running
    ) -> EngineSnapshot {
        EngineSnapshot(
            devices: [],
            output: EndpointState(deviceUID: "dell", level: 0.5, muted: false, control: control),
            input: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
            systemOutputUID: nil, capturePermission: permission,
            softwareVolumeStatus: status, superVolumeKeysEnabled: keysEnabled
        )
    }

    @Test func keysAreTakenWhereverAPressDoesSomething() {
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .software)))
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .notRequested, status: .inactive)))
        // Ours on an output with a volume of its own too (the owner,
        // 2026-12-16), or nothing else could be chosen there.
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .hardware)))
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .hardware, permission: .denied)))
        var safe = snapshot(control: .hardware)
        safe.safeMode = true
        #expect(!MediaKeyPolicy.shouldIntercept(safe))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .unavailable)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, keysEnabled: false)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .denied)))
        // While the system's prompt is up our volume cannot work yet; a key
        // taken now would do nothing the user can hear.
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .requesting)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, status: .quarantined(reason: "x"))))
    }

    @Test func actionsMapToEngineCommands() {
        let now = snapshot(control: .software)
        #expect(MediaKeyPolicy.command(for: .volumeUp(fine: false), in: now) == .stepOutputLevel(1, fine: false))
        #expect(MediaKeyPolicy.command(for: .volumeDown(fine: true), in: now) == .stepOutputLevel(-1, fine: true))
        #expect(MediaKeyPolicy.command(for: .mute, in: now) == .toggleOutputMute)
    }

    @Test func statusSymbolHasFourStepsPlusMuted() {
        #expect(Symbols.volume(level: 0.8, muted: true) == "speaker.slash.fill")
        #expect(Symbols.volume(level: 0, muted: false) == "speaker.fill")
        #expect(Symbols.volume(level: 0.2, muted: false) == "speaker.wave.1.fill")
        #expect(Symbols.volume(level: 0.5, muted: false) == "speaker.wave.2.fill")
        #expect(Symbols.volume(level: 1, muted: false) == "speaker.wave.3.fill")
    }

    /// The Clear design's display has one thin bar; a fine key press
    /// (a sixty-fourth) still moves it.
    @Test func hudBarFollowsTheLevel() {
        #expect(VolumeHUDView.barFraction(level: 0, muted: false) == 0)
        #expect(VolumeHUDView.barFraction(level: 1.0 / 64, muted: false) == 1.0 / 64)
        #expect(VolumeHUDView.barFraction(level: 0.5, muted: false) == 0.5)
        #expect(VolumeHUDView.barFraction(level: 1, muted: false) == 1)
    }

    @Test func hudBarIsEmptyWhenMutedAndStaysInRange() {
        #expect(VolumeHUDView.barFraction(level: 0.8, muted: true) == 0)
        #expect(VolumeHUDView.barFraction(level: 3, muted: false) == 1)
        #expect(VolumeHUDView.barFraction(level: -1, muted: false) == 0)
        #expect(VolumeHUDView.barFraction(level: .nan, muted: false) == 0)
    }
}
