import AppKit
@testable import MenuBarApp
import Testing

@Suite @MainActor struct MenuBarSymbolTests {
    @Test func theWaveGrowsWithTheVolume() {
        #expect(MenuBarSymbol.amplitude(level: 0, muted: false) == 0.35)
        #expect(MenuBarSymbol.amplitude(level: 1, muted: false) == 1)
        #expect(MenuBarSymbol.amplitude(level: 0.5, muted: false) == 0.675)
    }

    @Test func mutedTheWaveLiesFlat() {
        #expect(MenuBarSymbol.amplitude(level: 0.8, muted: true) == 0)
    }

    @Test func nonsenseLevelsAreHeldInRange() {
        #expect(MenuBarSymbol.amplitude(level: 7, muted: false) == 1)
        #expect(MenuBarSymbol.amplitude(level: -1, muted: false) == 0.35)
        #expect(MenuBarSymbol.amplitude(level: .nan, muted: false) == 0.35)
    }

    /// A template image takes the menu bar's own colour, light or dark.
    @Test func theImageIsAMenuBarTemplate() {
        let image = MenuBarSymbol.image(level: 0.6, muted: false)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 22, height: 18))
    }

    @Test func somethingIsActuallyDrawn() throws {
        for muted in [false, true] {
            let image = MenuBarSymbol.image(level: 0.6, muted: muted)
            let bitmap = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 44, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ))
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(x: 0, y: 0, width: 44, height: 36))
            NSGraphicsContext.restoreGraphicsState()
            var inked = 0
            for x in 0..<44 { for y in 0..<36 where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { inked += 1 } }
            #expect(inked > 60)
            #expect(inked < 44 * 36 / 2)
        }
    }
}
