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
    ///
    /// `keepingOutputs`: the same for an output whose session was there
    /// only for its tone, and whose tone has just gone flat.
    public static func wants(
        config: Config, snapshot: HALSnapshot, panelOpen: Bool = false, ownPID: Int32 = getpid(),
        keeping: Set<String> = [], keepingOutputs: Set<DeviceUID> = []
    ) -> [SessionSpec] {
        // Untouched audio is never captured: full level, unmuted and with
        // no tone of its own, the output in use plans nothing.
        var deviceSession: (device: DeviceInfo, gain: Float, tone: Tone, correction: HeadphoneCorrection?)?
        if let device = snapshot.device(snapshot.defaultOutput), device.supportsOutputTone {
            var gain: Float?
            if device.supportsSoftwareVolume, let volume = config.softwareVolume[device.uid],
               volume.muted || volume.level < 1 {
                gain = volume.muted ? 0 : VolumeTaper.gain(forSlider: volume.level)
            }
            let tone = outputTone(of: device, config: config)
            let correction = correction(of: device, config: config)
            if gain != nil || !tone.isFlat || correction != nil || keepingOutputs.contains(device.uid) {
                deviceSession = (device, gain ?? 1, tone, correction)
            }
        }

        // The outputs that repeat the one in use.
        let main = snapshot.device(snapshot.defaultOutput)
        let repeating = alsoOutputs(config.alsoOutputs, besides: main, in: snapshot)

        var strips: [SessionSpec] = []
        var copies: [SessionSpec] = []
        var leftOutOfMirrors: [Int32] = []
        var meters: [SessionSpec] = []
        var leftOutOfDeviceTap: [Int32] = []

        let groups = ProcessGrouper.groups(snapshot.processes, ownPID: ownPID)
        let feeds = RoutingPlanner.feeds(config: config, snapshot: snapshot)
        var muters: [String: AudibilityArbiter.Muter] = [:]

        for group in groups {
            let settings = config.apps[group.bundleID] ?? AppSettings()
            // Where the app plays by itself, and where the user sent it.
            let source = outputDevice(of: group, in: snapshot)
            if isExcluded(group.bundleID, settings) {
                // Left alone in the mixer, and routed all the same when the
                // user says so: that does not touch what it plays itself.
                muters[group.bundleID] = AudibilityArbiter.muter(
                    place: source, wantsStrip: false, feeds: feeds[group.bundleID] ?? []
                )
                // An app that is left alone follows the output's volume
                // where that volume is ours, or it would play at full
                // level. Where the output has a volume of its own, our
                // session is there only for the tone, and the app is left
                // out of it: untouched.
                if let deviceSession, source?.uid == deviceSession.device.uid,
                   !ExclusionPolicy.excludedAppsFollowDeviceVolume || !deviceSession.device.supportsSoftwareVolume {
                    leftOutOfDeviceTap += group.pids
                }
                // To repeat it elsewhere is not to leave it alone.
                leftOutOfMirrors += group.pids
                continue
            }
            let target = redirectTarget(settings, from: source, in: snapshot)
            guard let device = target ?? source, device.supportsAppSessions else { continue }

            let fed = feeds[group.bundleID] ?? []
            // An app that chose a closed virtual device by itself is not
            // let in, and a strip there would be: it is ours.
            let isShutOut = target == nil && config.virtualDevices.contains { $0.uid == device.uid && !$0.isOpen }
            let muter = AudibilityArbiter.muter(
                place: device,
                wantsStrip: !isShutOut
                    && (settings.changesSound || target != nil || keeping.contains(group.bundleID)),
                feeds: fed
            )
            muters[group.bundleID] = muter
            // Silenced where it plays, by a strip or by its way into a
            // virtual device: the output's own sessions leave it out.
            let hasStrip = muter != nil
            // A mirror would repeat the app as it was before its strip: an
            // app with a strip is repeated by copies of its own.
            if hasStrip { leftOutOfMirrors += group.pids }
            let isOnMain = device.uid == main?.uid
            let own = alsoOutputs(settings.alsoOutputs, besides: device, in: snapshot)
            let others = repeating.filter { output in !own.contains { $0.uid == output.uid } }
            let places: [DeviceInfo] = if hasStrip {
                isOnMain ? own + others : own
            } else {
                // The mirrors already carry it to the others.
                isOnMain ? own.filter { output in !repeating.contains { $0.uid == output.uid } } : own
            }
            // A device it feeds has it already.
            for place in places where !fed.contains(place.uid) {
                copies.append(SessionSpec(
                    kind: .appCopy, deviceUID: place.uid, sampleRate: place.sampleRate,
                    gain: (settings.muted ? 0 : BoostMapping.gain(forVolume: settings.volume))
                        * softwareGain(of: place, config: config, inUse: false),
                    appID: group.bundleID, processes: group.pids, tone: settings.tone.applied,
                    outputTone: outputTone(of: place, config: config), correction: correction(of: place, config: config)
                ))
            }

            if hasStrip {
                var gain = settings.muted ? 0 : BoostMapping.gain(forVolume: settings.volume)
                if let deviceSession, deviceSession.device.uid == source?.uid {
                    // The strip mutes the app where it plays, so that
                    // output's own tap must not carry it as well.
                    leftOutOfDeviceTap += group.pids
                }
                // Its way into the virtual device is planned with the rest
                // of them, below.
                if case .feed = muter { continue }
                // The output's own tone, like its volume, is the strip's to
                // apply: on the output the app was sent to, where nothing
                // else would, and on the output in use, whose own tap the
                // strip takes the app out of.
                var toneOfOutput = Tone()
                var correctionOfOutput: HeadphoneCorrection?
                if let target {
                    // Nothing else turns the app down on the output it was
                    // sent to: the strip applies that output's own volume.
                    gain *= softwareGain(of: target, config: config, inUse: target.uid == snapshot.defaultOutput)
                    toneOfOutput = outputTone(of: target, config: config)
                    correctionOfOutput = correction(of: target, config: config)
                } else if device.uid == snapshot.defaultOutput {
                    if let deviceSession, deviceSession.device.uid == device.uid {
                        // The strip takes the app out of the output's own tap,
                        // so it has to apply the output's volume itself.
                        gain *= deviceSession.gain
                    }
                    toneOfOutput = outputTone(of: device, config: config)
                    correctionOfOutput = correction(of: device, config: config)
                }
                strips.append(SessionSpec(
                    kind: .app, deviceUID: device.uid, sampleRate: device.sampleRate, gain: gain,
                    appID: group.bundleID, processes: group.pids, tone: settings.tone.applied,
                    outputTone: toneOfOutput, correction: correctionOfOutput
                ))
            } else if panelOpen, group.isApp, group.isPlaying, meters.count < meterLimit {
                meters.append(SessionSpec(
                    kind: .meter, deviceUID: device.uid, sampleRate: device.sampleRate, gain: 0,
                    appID: group.bundleID, processes: group.pids
                ))
            }
        }

        // Copies first: the mirrors let go of an app as soon as anything new
        // runs, and its copy has to be there by then.
        var specs = copies + strips + RoutingPlanner.wants(
            config: config, snapshot: snapshot, groups: groups, muters: muters
        ) + meters
        for place in repeating {
            let feeding = groups.filter { feeds[$0.bundleID]?.contains(place.uid) == true }.flatMap(\.pids)
            specs.append(SessionSpec(
                kind: .mirror, deviceUID: place.uid, sampleRate: place.sampleRate,
                gain: softwareGain(of: place, config: config, inUse: false),
                processes: Set(leftOutOfMirrors + feeding).sorted(), outputTone: outputTone(of: place, config: config),
                correction: correction(of: place, config: config), sourceUID: main?.uid
            ))
        }
        if let deviceSession {
            specs.append(SessionSpec(
                kind: .deviceVolume, deviceUID: deviceSession.device.uid,
                sampleRate: deviceSession.device.sampleRate, gain: deviceSession.gain,
                processes: leftOutOfDeviceTap.sorted(), outputTone: deviceSession.tone,
                correction: deviceSession.correction
            ))
        }
        return specs
    }

    /// The sessions to run now. A refused tap starts normally and delivers
    /// silence while muting what it taps, so nothing runs until the
    /// permission is known to be granted.
    ///
    /// A virtual device has an input, and opening a device that has one may
    /// have the system ask for the microphone while the sound is starting.
    /// So until that permission is there the virtual devices are planned for
    /// as if they were unplugged: an app that was sent to one stays where it
    /// plays, with its own volume and the output's.
    public static func plan(
        config: Config, snapshot: HALSnapshot, permission: CapturePermission,
        microphone: CapturePermission = .granted,
        panelOpen: Bool = false, ownPID: Int32 = getpid(), keeping: Set<String> = [],
        keepingOutputs: Set<DeviceUID> = []
    ) -> [SessionSpec] {
        guard permission == .granted else { return [] }
        var snapshot = snapshot
        if microphone != .granted { snapshot.devices.removeAll(where: \.isOurs) }
        return wants(
            config: config, snapshot: snapshot, panelOpen: panelOpen, ownPID: ownPID,
            keeping: keeping, keepingOutputs: keepingOutputs
        )
    }

    /// The equaliser and balance of an output, as they are heard; flat for
    /// an output that cannot carry one.
    static func outputTone(of device: DeviceInfo, config: Config) -> Tone {
        guard device.supportsOutputTone else { return Tone() }
        return config.outputTone[device.uid]?.applied ?? Tone()
    }

    /// The correction of an output, when there is one to hear.
    static func correction(of device: DeviceInfo, config: Config) -> HeadphoneCorrection? {
        guard device.supportsOutputTone, let correction = config.corrections[device.uid], correction.isHeard else { return nil }
        return correction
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

    /// The outputs of this list that can play now, besides the one where the
    /// sound is heard anyway. None at all where there is no such one.
    static func alsoOutputs(_ list: [DeviceUID], besides first: DeviceInfo?, in snapshot: HALSnapshot) -> [DeviceInfo] {
        guard let first else { return [] }
        return list.compactMap(snapshot.device).filter { $0.uid != first.uid && $0.supportsAppSessions }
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
