import CoreGraphics
@testable import MenuBarApp
import Testing

@Suite struct MediaKeyDecoderTests {
    private func decode(_ data1: Int, _ flags: CGEventFlags = []) -> MediaKeyAction? {
        MediaKeyDecoder.decode(data1: data1, flags: flags)
    }

    @Test func decodesVolumeUpDown() {
        #expect(decode(0x0000_0A00) == .volumeUp(fine: false))
        #expect(decode(0x0001_0A00) == .volumeDown(fine: false))
    }

    @Test func decodesMute() { #expect(decode(0x0007_0A00) == .mute) }
    @Test func keyUpIsIgnored() { #expect(decode(0x0000_0B00) == nil) }
    @Test func repeatCountsAsPress() { #expect(decode(0x0000_0A01) == .volumeUp(fine: false)) }
    @Test func otherMediaKeysAreIgnored() { #expect(decode(0x0010_0A00) == nil) }

    @Test func shiftOptionMeansFine() {
        #expect(decode(0x0000_0A00, [.maskShift, .maskAlternate]) == .volumeUp(fine: true))
        #expect(decode(0x0001_0A00, [.maskShift, .maskAlternate]) == .volumeDown(fine: true))
        #expect(decode(0x0000_0A00, [.maskShift]) == .volumeUp(fine: false))
        #expect(decode(0x0000_0A00, [.maskAlternate]) == .volumeUp(fine: false))
    }
}
