/// Decides which sessions should exist. Pure: same inputs, same plan.
public enum GraphPlanner {
    /// The sessions the settings call for, whether or not we may capture yet.
    public static func wants(config: Config, snapshot: HALSnapshot) -> [SessionSpec] {
        guard let device = snapshot.device(snapshot.defaultOutput), device.supportsSoftwareVolume,
              let volume = config.softwareVolume[device.uid],
              volume.muted || volume.level < 1 else { return [] }
        // Untouched audio is never captured: full level and unmuted plans nothing.
        let gain = volume.muted ? 0 : VolumeTaper.gain(forSlider: volume.level)
        return [SessionSpec(kind: .deviceVolume, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain)]
    }

    /// The sessions to run now. A refused tap starts normally and delivers
    /// silence while muting what it taps, so nothing runs until the
    /// permission is known to be granted.
    public static func plan(
        config: Config, snapshot: HALSnapshot, permission: CapturePermission
    ) -> [SessionSpec] {
        permission == .granted ? wants(config: config, snapshot: snapshot) : []
    }
}
