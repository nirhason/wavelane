import AudioEngine
@testable import MenuBarApp
import Testing

@MainActor @Suite struct MediaKeyTapTests {
    @Test func tapDisabledMeansKeysPassThrough() {
        let tap = MediaKeyTap(shouldIntercept: { true }, handle: { _ in })
        #expect(!tap.isActive)
        #expect(tap.verdict(for: .volumeUp(fine: false)) == false)
    }

    @Test func hardwareOutputMeansKeysPassThrough() {
        let tap = MediaKeyTap(shouldIntercept: { false }, handle: { _ in })
        #expect(tap.verdict(for: .volumeUp(fine: false), tapActive: true) == false)
    }

    @Test func softwareOutputWithAnActiveTapSwallowsVolumeKeys() {
        let tap = MediaKeyTap(shouldIntercept: { true }, handle: { _ in })
        #expect(tap.verdict(for: .volumeDown(fine: true), tapActive: true))
        #expect(tap.verdict(for: .mute, tapActive: true))
    }

    @Test func nonVolumeEventPassesThrough() {
        let tap = MediaKeyTap(shouldIntercept: { true }, handle: { _ in })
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

    @Test func keysAreTakenOnlyForWorkingSoftwareVolume() {
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .software)))
        #expect(MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .notRequested, status: .inactive)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .hardware)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .unavailable)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, keysEnabled: false)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .denied)))
        // While the system's prompt is up our volume cannot work yet; a key
        // taken now would do nothing the user can hear.
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, permission: .requesting)))
        #expect(!MediaKeyPolicy.shouldIntercept(snapshot(control: .software, status: .quarantined(reason: "x"))))
    }

    @Test func actionsMapToEngineCommands() {
        #expect(MediaKeyPolicy.command(for: .volumeUp(fine: false)) == .stepOutputLevel(1, fine: false))
        #expect(MediaKeyPolicy.command(for: .volumeDown(fine: true)) == .stepOutputLevel(-1, fine: true))
        #expect(MediaKeyPolicy.command(for: .mute) == .toggleOutputMute)
    }

    @Test func statusSymbolHasFourStepsPlusMuted() {
        #expect(Symbols.volume(level: 0.8, muted: true) == "speaker.slash.fill")
        #expect(Symbols.volume(level: 0, muted: false) == "speaker.fill")
        #expect(Symbols.volume(level: 0.2, muted: false) == "speaker.wave.1.fill")
        #expect(Symbols.volume(level: 0.5, muted: false) == "speaker.wave.2.fill")
        #expect(Symbols.volume(level: 1, muted: false) == "speaker.wave.3.fill")
    }

    @Test func hudBarFillsSegmentsInQuarterSteps() {
        #expect(VolumeHUDView.fill(ofSegment: 0, level: 0) == 0)
        #expect(VolumeHUDView.fill(ofSegment: 0, level: 1.0 / 64) == 0.25)
        #expect(VolumeHUDView.fill(ofSegment: 7, level: 0.5) == 1)
        #expect(VolumeHUDView.fill(ofSegment: 8, level: 0.5) == 0)
        #expect(VolumeHUDView.fill(ofSegment: 15, level: 1) == 1)
    }
}
