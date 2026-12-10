/// Decides which sessions should exist. Pure: same inputs, same plan.
public enum GraphPlanner {
    public static func plan(
        config: Config, snapshot: HALSnapshot, permission: CapturePermission
    ) -> [SessionSpec] {
        guard permission != .denied,
              let device = snapshot.device(snapshot.defaultOutput),
              device.isAlive, device.outputChannels > 0, !device.hasHardwareOutputVolume,
              device.sampleRate.isFinite, device.sampleRate >= 1,
              let volume = config.softwareVolume[device.uid],
              volume.muted || volume.level < 1 else { return [] }
        // Untouched audio is never captured: full level and unmuted plans nothing.
        let gain = volume.muted ? 0 : VolumeTaper.gain(forSlider: volume.level)
        return [SessionSpec(kind: .deviceVolume, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain)]
    }
}
