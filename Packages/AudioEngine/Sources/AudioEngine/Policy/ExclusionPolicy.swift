import Foundation

/// Why an app is left alone: never tapped, so nothing this app does can touch
/// its sound.
public enum ExclusionReason: String, Sendable, Codable, Equatable {
    /// A call app. Its sound and its echo cancelling belong together.
    case conferencing
    /// A music-making app, where added delay or a changed level is a fault.
    case proAudio
    /// The user said so.
    case user
}

/// Which apps are left alone unless the user says otherwise.
///
/// Routing an app's sound through a strip adds one buffer of delay (about
/// 10 ms) and a second copy of its level control. For nearly every app that
/// is unnoticeable. Two kinds of app are different:
///
/// - **Call apps** cancel echo by comparing what they play with what the
///   microphone hears. Delaying or rescaling what they play, behind their
///   back, can bring the echo back for the other side of the call.
/// - **Music-making apps** are used with the delay tuned by hand, and their
///   own meters must show what really reaches the speakers.
///
/// So both kinds get no strip by default. The user can lift that for any one
/// app, and can add any other app to the list.
///
/// **Software device volume still applies to them** (decided 2026-12-16).
/// On a monitor with no volume of its own, turning the output down turns
/// everything down, a call included: a volume control that left one app at
/// full level would be a fault, and a louder one than a little extra delay.
public enum ExclusionPolicy {
    /// Whether an app that is left alone still follows the output's own
    /// software volume.
    public static let excludedAppsFollowDeviceVolume = true

    /// Why this app is left alone by default, or nil when it is not.
    public static func defaultReason(forBundleID bundleID: String) -> ExclusionReason? {
        let id = bundleID.lowercased()
        if matches(id, conferencing) { return .conferencing }
        if matches(id, proAudio) { return .proAudio }
        return nil
    }

    /// A listed name matches itself, and itself followed by a version number
    /// ("com.steinberg.cubase13"), and nothing else.
    private static func matches(_ id: String, _ names: [String]) -> Bool {
        names.contains { name in
            guard id.hasPrefix(name) else { return false }
            return id.dropFirst(name.count).allSatisfy(\.isNumber)
        }
    }

    private static let conferencing = [
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.apple.facetime",
        "cisco-systems.spark",
        "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager",
        "com.skype.skype",
        "com.logmein.gotomeeting",
        "com.ringcentral.glip",
    ]

    private static let proAudio = [
        "com.apple.logic",
        "com.apple.garageband",
        "com.apple.mainstage",
        "com.ableton.live",
        "com.avid.protools",
        "com.steinberg.cubase",
        "com.steinberg.nuendo",
        "com.presonus.studioone",
        "com.bitwig.studio",
        "com.cockos.reaper",
        "com.image-line.flstudio",
        "com.reasonstudios.reason",
    ]
}
