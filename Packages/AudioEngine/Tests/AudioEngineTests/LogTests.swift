import Testing
@testable import AudioEngine

/// Device identifiers can be hardware addresses (a Bluetooth headset's is its
/// MAC address), and the log is kept on disk: it names devices by a short
/// one-way tag instead.
@Suite struct LogTests {
    private let headset = "12-34-56-78-9A-BC:output"

    @Test func aDeviceTagHidesTheIdentifierAndStaysTheSame() {
        let tag = Log.tag(headset)
        #expect(tag == "dev-7fb48aee")
        #expect(!tag.contains("34-0E"))
        #expect(Log.tag(headset) == tag)
        #expect(Log.tag("BuiltInSpeakerDevice") != tag)
    }

    @Test func aSessionNameKeepsItsKindAndRateButNotItsDevice() {
        let name = Log.name(ofSession: "deviceVolume:\(headset):48000")
        #expect(name == "deviceVolume:\(Log.tag(headset)):48000")
        #expect(!name.contains("34-0E"))
    }

    @Test func aNameThatIsNotASessionNameIsHiddenWhole() {
        #expect(Log.name(ofSession: headset.replacingOccurrences(of: ":", with: "")) == Log.tag("12-34-56-78-9A-BCoutput"))
        #expect(Log.name(ofSession: "a:b") == Log.tag("a:b"))
    }

    @Test func anErrorAboutAMissingDeviceNamesItByItsTag() {
        let text = Log.describe(SessionError.deviceNotFound(headset))
        #expect(text == "deviceNotFound(\(Log.tag(headset)))")
        #expect(Log.describe(SessionError.permissionDenied) == "permissionDenied")
    }
}
