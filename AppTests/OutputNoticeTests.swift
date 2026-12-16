import AudioEngine
import Testing
@testable import MenuBarApp

@Suite struct OutputNoticeTests {
    private func snapshot(
        control: VolumeControlKind, permission: CapturePermission = .granted, status: SessionStatus = .running,
        tone: Tone = Tone(), toneAvailable: Bool = true, level: Float = 0.5
    ) -> EngineSnapshot {
        var snapshot = EngineSnapshot(
            devices: [], output: EndpointState(deviceUID: "out", level: level, muted: false, control: control),
            input: EndpointState(deviceUID: nil, level: 0, muted: false, control: .unavailable),
            systemOutputUID: nil, capturePermission: permission, softwareVolumeStatus: status,
            superVolumeKeysEnabled: false
        )
        snapshot.outputTone = tone
        snapshot.outputToneAvailable = toneAvailable
        return snapshot
    }

    private let bass = Tone(equalizerOn: true, bands: [6, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    private let stopped = SessionStatus.quarantined(reason: "test")

    @Test func nothingIsSaidWhileAllIsWell() {
        #expect(OutputNotice.choose(for: snapshot(control: .software)) == nil)
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, tone: bass)) == nil)
    }

    @Test func softwareVolumeSaysWhatIsWrongWithIt() {
        #expect(OutputNotice.choose(for: snapshot(control: .software, permission: .denied)) == .needsAccessForVolume)
        #expect(OutputNotice.choose(for: snapshot(control: .software, status: stopped)) == .volumeStopped)
        // Also when the output has a tone as well: the volume is what matters most.
        #expect(OutputNotice.choose(for: snapshot(control: .software, status: stopped, tone: bass)) == .volumeStopped)
    }

    /// An output with a volume of its own has a session of ours only for
    /// its equaliser. When that fails, the lit button would be a lie.
    @Test func anEqualiserThatIsNotHeardSaysSo() {
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, status: stopped, tone: bass)) == .toneStopped)
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, permission: .denied, tone: bass)) == .needsAccessForTone)
    }

    /// At full level the volume asks for nothing: the session is there for
    /// the tone, and the tone is what stopped.
    @Test func atFullLevelItIsTheToneThatStopped() {
        #expect(OutputNotice.choose(for: snapshot(control: .software, status: stopped, tone: bass, level: 1)) == .toneStopped)
    }

    /// With nothing of ours on the output there is nothing to report.
    @Test func anOutputWeDoNotTouchSaysNothing() {
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, permission: .denied)) == nil)
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, status: stopped)) == nil)
        let off = Tone(equalizerOn: false, bands: [6, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, status: stopped, tone: off)) == nil)
        #expect(OutputNotice.choose(for: snapshot(control: .hardware, status: stopped, tone: bass, toneAvailable: false)) == nil)
    }
}
