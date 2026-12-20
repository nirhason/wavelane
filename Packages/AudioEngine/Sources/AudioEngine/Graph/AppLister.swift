import Foundation

/// One app's row in the mixer.
public struct AppState: Sendable, Equatable, Identifiable {
    /// The app's bundle identifier.
    public var id: String
    public var name: String
    /// The app's own process, for its icon; 0 when the app is not running.
    public var mainPID: Int32
    /// 0...4, where 1 is 100%.
    public var volume: Float
    public var muted: Bool
    public var pinned: Bool
    public var hidden: Bool
    /// Why the app is left alone, or nil when it can be controlled.
    public var exclusion: ExclusionReason?
    public var isPlaying: Bool
    /// False for a pinned app that has no audio open right now.
    public var isPresent: Bool
    /// The app's own strip: inactive while its sound is untouched.
    public var status: SessionStatus
    /// False while the app plays to an output this version cannot put a
    /// strip on (one that has inputs of its own).
    public var isControllable: Bool
    /// The output the user sent the app to, plugged in or not; nil when the
    /// app plays wherever it plays by itself.
    public var outputDeviceUID: DeviceUID?
    /// The app's equaliser and balance.
    public var tone: Tone

    /// The output the app is heard on right now: the one it was sent to
    /// when that is plugged in, otherwise the one it plays to by itself,
    /// which need not be the output in use. Nil for an app that is not
    /// running or has no output open.
    public var heardOn: DeviceUID?

    /// The outputs the app plays on besides, plugged in or not.
    public var alsoOutputs: [DeviceUID]

    public init(
        id: String, name: String, mainPID: Int32, volume: Float, muted: Bool, pinned: Bool, hidden: Bool,
        exclusion: ExclusionReason?, isPlaying: Bool, isPresent: Bool, status: SessionStatus, isControllable: Bool,
        outputDeviceUID: DeviceUID? = nil, tone: Tone = Tone(), alsoOutputs: [DeviceUID] = [],
        heardOn: DeviceUID? = nil
    ) {
        self.heardOn = heardOn
        self.alsoOutputs = alsoOutputs
        self.tone = tone
        self.id = id
        self.name = name
        self.mainPID = mainPID
        self.volume = volume
        self.muted = muted
        self.pinned = pinned
        self.hidden = hidden
        self.exclusion = exclusion
        self.isPlaying = isPlaying
        self.isPresent = isPresent
        self.status = status
        self.isControllable = isControllable
        self.outputDeviceUID = outputDeviceUID
    }
}

/// Decides which apps get a row. Pure.
///
/// Many apps open audio the moment they launch and never make a sound; a
/// mixer listing them all would be mostly noise. An app gets a row when it
/// is playing, when it has played since it opened audio, or when the user
/// has changed something about it. A pinned app keeps its row even while it
/// is not running.
public enum AppLister {
    public static func rows(
        groups: [AppGroup], config: Config, seenPlaying: Set<String>, snapshot: HALSnapshot,
        statuses: [String: SessionStatus]
    ) -> [AppState] {
        var rows: [AppState] = []
        for group in groups where group.isApp {
            let settings = config.apps[group.bundleID] ?? AppSettings()
            guard group.isPlaying || seenPlaying.contains(group.bundleID) || !settings.isDefault else { continue }
            rows.append(AppState(
                id: group.bundleID, name: group.name, mainPID: group.mainPID,
                volume: settings.volume, muted: settings.muted, pinned: settings.pinned, hidden: settings.hidden,
                exclusion: exclusion(group.bundleID, settings),
                isPlaying: group.isPlaying, isPresent: true,
                status: statuses[group.bundleID] ?? .inactive,
                isControllable: controllable(group, settings, snapshot),
                outputDeviceUID: settings.outputDeviceUID, tone: settings.tone,
                alsoOutputs: settings.alsoOutputs, heardOn: heard(group, settings, snapshot)?.uid
            ))
        }
        let present = Set(groups.map(\.bundleID))
        for (id, settings) in config.apps where settings.pinned && !present.contains(id) {
            rows.append(AppState(
                id: id, name: settings.name.isEmpty ? id : settings.name, mainPID: 0,
                volume: settings.volume, muted: settings.muted, pinned: true, hidden: settings.hidden,
                exclusion: exclusion(id, settings), isPlaying: false, isPresent: false,
                status: .inactive, isControllable: true, outputDeviceUID: settings.outputDeviceUID, tone: settings.tone,
                alsoOutputs: settings.alsoOutputs
            ))
        }
        return rows.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    /// A strip can run where the app is heard: the output it was sent to,
    /// or else the one it plays to.
    private static func controllable(_ group: AppGroup, _ settings: AppSettings, _ snapshot: HALSnapshot) -> Bool {
        heard(group, settings, snapshot)?.supportsAppSessions ?? false
    }

    /// Where the app is heard: the output it was sent to, or else the one
    /// it plays to.
    private static func heard(_ group: AppGroup, _ settings: AppSettings, _ snapshot: HALSnapshot) -> DeviceInfo? {
        let source = GraphPlanner.outputDevice(of: group, in: snapshot)
        return GraphPlanner.redirectTarget(settings, from: source, in: snapshot) ?? source
    }

    /// Why the app is left alone: the user's own answer when there is one,
    /// otherwise the default for its kind of app.
    public static func exclusion(_ bundleID: String, _ settings: AppSettings) -> ExclusionReason? {
        switch settings.excluded {
        case true?: .user
        case false?: nil
        case nil: ExclusionPolicy.defaultReason(forBundleID: bundleID)
        }
    }
}
