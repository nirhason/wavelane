import AudioEngine
import Testing

@Suite struct ExclusionPolicyTests {
    @Test func callAppsAreLeftAlone() {
        for bundleID in ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime",
                         "Cisco-Systems.Spark", "com.skype.skype"] {
            #expect(ExclusionPolicy.defaultReason(forBundleID: bundleID) == .conferencing)
        }
    }

    @Test func musicMakingAppsAreLeftAlone() {
        for bundleID in ["com.apple.logic10", "com.apple.garageband10", "com.ableton.live",
                         "com.steinberg.cubase13", "com.cockos.reaper", "com.avid.ProTools"] {
            #expect(ExclusionPolicy.defaultReason(forBundleID: bundleID) == .proAudio)
        }
    }

    @Test func everydayAppsAreNot() {
        for bundleID in ["com.apple.Safari", "com.apple.Music", "com.spotify.client", "com.google.Chrome",
                         "com.hnc.Discord", "com.tinyspeck.slackmacgap", ""] {
            #expect(ExclusionPolicy.defaultReason(forBundleID: bundleID) == nil)
        }
    }

    @Test func capitalsDoNotMatter() {
        #expect(ExclusionPolicy.defaultReason(forBundleID: "US.ZOOM.XOS") == .conferencing)
        #expect(ExclusionPolicy.defaultReason(forBundleID: "com.apple.facetime") == .conferencing)
    }

    /// A name that merely starts like a listed app is a different app.
    @Test func aLookalikeNameIsNotMatched() {
        #expect(ExclusionPolicy.defaultReason(forBundleID: "us.zoom.xosfake") == nil)
        #expect(ExclusionPolicy.defaultReason(forBundleID: "com.apple.logic10.helper.thing.else") == nil)
    }

    @Test func turningTheOutputDownAlsoTurnsACallDown() {
        #expect(ExclusionPolicy.excludedAppsFollowDeviceVolume)
    }
}
