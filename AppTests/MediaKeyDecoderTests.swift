@testable import MenuBarApp
import Testing

@Suite struct MediaKeyDecoderTests {
    private func decode(_ data1: Int) -> VolumeKey? { MediaKeyDecoder.decode(data1: data1) }

    @Test func decodesVolumeUpDown() {
        #expect(decode(0x0000_0A00) == .up)
        #expect(decode(0x0001_0A00) == .down)
    }

    @Test func decodesMute() { #expect(decode(0x0007_0A00) == .mute) }
    @Test func keyUpIsIgnored() { #expect(decode(0x0000_0B00) == nil) }
    @Test func repeatCountsAsPress() { #expect(decode(0x0000_0A01) == .up) }
    @Test func otherMediaKeysAreIgnored() { #expect(decode(0x0010_0A00) == nil) }
}
