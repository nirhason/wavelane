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
    public static func wants(
        config: Config, snapshot: HALSnapshot, panelOpen: Bool = false, ownPID: Int32 = getpid()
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
            let device = outputDevice(of: group, in: snapshot)
            if isExcluded(group.bundleID, settings) {
                if !ExclusionPolicy.excludedAppsFollowDeviceVolume, device?.uid == deviceSession?.device.uid {
                    leftOutOfDeviceTap += group.pids
                }
                continue
            }
            guard let device, device.supportsAppSessions else { continue }

            if settings.changesSound {
                var gain = settings.muted ? 0 : BoostMapping.gain(forVolume: settings.volume)
                if let deviceSession, deviceSession.device.uid == device.uid {
                    // The strip takes the app out of the output's own tap, so
                    // it has to apply the output's volume itself.
                    gain *= deviceSession.gain
                    leftOutOfDeviceTap += group.pids
                }
                strips.append(SessionSpec(
                    kind: .app, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain,
                    appID: group.bundleID, processes: group.pids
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
        panelOpen: Bool = false, ownPID: Int32 = getpid()
    ) -> [SessionSpec] {
        permission == .granted
            ? wants(config: config, snapshot: snapshot, panelOpen: panelOpen, ownPID: ownPID) : []
    }

    /// Whether the app is left alone: the user's own answer when there is
    /// one, otherwise the default for its kind of app.
    public static func isExcluded(_ bundleID: String, _ settings: AppSettings) -> Bool {
        settings.excluded ?? (ExclusionPolicy.defaultReason(forBundleID: bundleID) != nil)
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
