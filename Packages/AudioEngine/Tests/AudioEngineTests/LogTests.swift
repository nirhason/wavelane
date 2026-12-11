import CryptoKit
import Foundation
import Testing
@testable import AudioEngine

/// Device identifiers can be hardware addresses (a Bluetooth headset's is its
/// MAC address), and the log is kept on disk: it names devices by a short
/// one-way tag instead.
@Suite struct LogTests {
    private let headset = "12-34-56-78-9A-BC:output"

    @Test func aDeviceTagHidesTheIdentifierAndStaysTheSame() {
        let tag = Log.tag(headset)
        #expect(tag.wholeMatch(of: /dev-[0-9a-f]{8}/) != nil)
        #expect(!tag.contains("34-0E"))
        #expect(Log.tag(headset) == tag)
        #expect(Log.tag("BuiltInSpeakerDevice") != tag)
    }

    /// A hardware address has few possible values: a plain hash of one can be
    /// found again by trying them all. The tag depends on a key that is
    /// never written to the log.
    @Test func aTagCannotBeWorkedOutWithoutTheKey() {
        let one = SymmetricKey(data: Data(repeating: 1, count: 32))
        let other = SymmetricKey(data: Data(repeating: 2, count: 32))
        #expect(Log.tag(headset, key: one) == Log.tag(headset, key: one))
        #expect(Log.tag(headset, key: one) != Log.tag(headset, key: other))
        // The first four bytes of the plain SHA-256 of the identifier.
        #expect(Log.tag(headset) != "dev-7fb48aee")
    }

    @Test func theKeyIsMadeOnceAndKept() throws {
        let suite = "LogTests.theKeyIsMadeOnceAndKept"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = Log.tagKey(in: defaults)
        #expect(first.bitCount == 256)
        #expect(Log.tag(headset, key: Log.tagKey(in: defaults)) == Log.tag(headset, key: first))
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
