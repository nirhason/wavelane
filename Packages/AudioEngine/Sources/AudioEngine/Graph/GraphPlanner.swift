import Foundation

/// Decides which sessions should exist. Pure: same inputs, same plan.
///
/// The order of the plan matters to the reconciler: app strips come before
/// the output's own session, so that a strip is running by the time the
/// output's tap lets go of that app.
public enum GraphPlanner {
    /// The most apps that are listened to for their meters at one time.
    public static let meterLimit = 12

    /// The sessions the settings call for, whether or not we may capture yet.
    ///
    /// `keeping`: apps whose strip stays although their settings no longer
    /// call for one. A slider dragged through 100% passes through "nothing
    /// to do", and stopping and starting the strip there would be heard.
    public static func wants(
        config: Config, snapshot: HALSnapshot, panelOpen: Bool = false, ownPID: Int32 = getpid(),
        keeping: Set<String> = []
    ) -> [SessionSpec] {
        // Untouched audio is never captured: full level and unmuted plans nothing.
        var deviceSession: (device: DeviceInfo, gain: Float)?
        if let device = snapshot.device(snapshot.defaultOutput), device.supportsSoftwareVolume,
           let volume = config.softwareVolume[device.uid], volume.muted || volume.level < 1 {
            deviceSession = (device, volume.muted ? 0 : VolumeTaper.gain(forSlider: volume.level))
        }

        var strips: [SessionSpec] = []
        var meters: [SessionSpec] = []
        var leftOutOfDeviceTap: [Int32] = []

        for group in ProcessGrouper.groups(snapshot.processes, ownPID: ownPID) {
            let settings = config.apps[group.bundleID] ?? AppSettings()
            // Where the app plays by itself, and where the user sent it.
            let source = outputDevice(of: group, in: snapshot)
            if isExcluded(group.bundleID, settings) {
                if !ExclusionPolicy.excludedAppsFollowDeviceVolume, source?.uid == deviceSession?.device.uid {
                    leftOutOfDeviceTap += group.pids
                }
                continue
            }
            let target = redirectTarget(settings, from: source, in: snapshot)
            guard let device = target ?? source, device.supportsAppSessions else { continue }

            if settings.changesSound || target != nil || keeping.contains(group.bundleID) {
                var gain = settings.muted ? 0 : BoostMapping.gain(forVolume: settings.volume)
                if let deviceSession, deviceSession.device.uid == source?.uid {
                    // The strip mutes the app where it plays, so that
                    // output's own tap must not carry it as well.
                    leftOutOfDeviceTap += group.pids
                }
                if let target {
                    // Nothing else turns the app down on the output it was
                    // sent to: the strip applies that output's own volume.
                    gain *= softwareGain(of: target, config: config, inUse: target.uid == snapshot.defaultOutput)
                } else if let deviceSession, deviceSession.device.uid == device.uid {
                    // The strip takes the app out of the output's own tap, so
                    // it has to apply the output's volume itself.
                    gain *= deviceSession.gain
                }
                strips.append(SessionSpec(
                    kind: .app, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain,
                    appID: group.bundleID, processes: group.pids, tone: settings.tone.applied
                ))
            } else if panelOpen, group.isApp, group.isPlaying, meters.count < meterLimit {
                meters.append(SessionSpec(
                    kind: .meter, deviceUID: device.uid, sampleRate: device.sampleRate, gain: 0,
                    appID: group.bundleID, processes: group.pids
                ))
            }
        }

        var specs = strips + meters
        if let deviceSession {
            specs.append(SessionSpec(
                kind: .deviceVolume, deviceUID: deviceSession.device.uid,
                sampleRate: deviceSession.device.sampleRate, gain: deviceSession.gain,
                processes: leftOutOfDeviceTap.sorted()
            ))
        }
        return specs
    }

    /// The sessions to run now. A refused tap starts normally and delivers
    /// silence while muting what it taps, so nothing runs until the
    /// permission is known to be granted.
    public static func plan(
        config: Config, snapshot: HALSnapshot, permission: CapturePermission,
        panelOpen: Bool = false, ownPID: Int32 = getpid(), keeping: Set<String> = []
    ) -> [SessionSpec] {
        permission == .granted
            ? wants(config: config, snapshot: snapshot, panelOpen: panelOpen, ownPID: ownPID, keeping: keeping) : []
    }

    /// Whether the app is left alone: the user's own answer when there is
    /// one, otherwise the default for its kind of app.
    public static func isExcluded(_ bundleID: String, _ settings: AppSettings) -> Bool {
        settings.excluded ?? (ExclusionPolicy.defaultReason(forBundleID: bundleID) != nil)
    }

    /// The output the user sent the app to, when that is somewhere else
    /// than where it plays and a strip can run there. An output that is
    /// unplugged is no target: the app stays where it is until it returns.
    static func redirectTarget(_ settings: AppSettings, from source: DeviceInfo?, in snapshot: HALSnapshot) -> DeviceInfo? {
        guard let target = snapshot.device(settings.outputDeviceUID), target.supportsAppSessions,
              target.uid != source?.uid else { return nil }
        return target
    }

    /// What an output's saved software volume makes of a sound played there.
    static func softwareGain(of device: DeviceInfo, config: Config, inUse: Bool) -> Float {
        guard device.supportsSoftwareVolume, let volume = config.softwareVolume[device.uid] else { return 1 }
        // A mute counts only on the output in use, where the Output row
        // shows it and can undo it. The level counts anywhere: it is all
        // that turns down an output with no volume of its own.
        return volume.muted && inUse ? 0 : VolumeTaper.gain(forSlider: volume.level)
    }

    /// Where the app is heard: the one device it plays to. An app that has
    /// not chosen yet, or plays to several, is taken to be on the default output.
    static func outputDevice(of group: AppGroup, in snapshot: HALSnapshot) -> DeviceInfo? {
        if group.outputDevices.count == 1, let device = snapshot.device(group.outputDevices.first) {
            return device
        }
        return snapshot.device(snapshot.defaultOutput)
    }
}
