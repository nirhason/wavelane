import AppKit
import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

@MainActor @Suite struct SavedPresetsTests {
    private let mine = Tone(equalizerOn: true, bands: [3, 2, 1], preamp: -2, balance: 0.4)

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "SavedPresetsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func aSavedPresetIsThereAfterAnotherLaunch() throws {
        try withDefaults { defaults in
            #expect(SavedPresets(defaults: defaults).save("  Evening ", from: mine))
            let later = SavedPresets(defaults: defaults).all
            #expect(later == [TonePreset(name: "Evening", bands: mine.bands, preamp: -2)])
        }
    }

    @Test func aDeletedPresetStaysDeleted() throws {
        try withDefaults { defaults in
            let presets = SavedPresets(defaults: defaults)
            presets.save("One", from: mine)
            presets.save("Two", from: mine)
            presets.delete("One")
            #expect(SavedPresets(defaults: defaults).all.map(\.name) == ["Two"])
        }
    }

    @Test func whatCannotBeReadIsNoPresets() throws {
        try withDefaults { defaults in
            defaults.set(Data("broken".utf8), forKey: "equalizerPresets")
            #expect(SavedPresets(defaults: defaults).all.isEmpty)
        }
    }

    @Test func anyNumberCanBeSavedAndTheyAreInOrder() {
        let presets = SavedPresets()
        for name in ["Preset 10", "Preset 2", "בס חזק"] { presets.save(name, from: mine) }
        #expect(presets.all.count == 3)
        #expect(presets.all.map(\.name).firstIndex(of: "Preset 2")! < presets.all.map(\.name).firstIndex(of: "Preset 10")!)
    }

    @Test func aNameInUseIsReplacedAndABuiltInOneIsNot() {
        let presets = SavedPresets()
        #expect(presets.check("Evening") == .new)
        presets.save("Evening", from: mine)
        #expect(presets.check("evening ") == .replaces)
        presets.save("evening", from: Tone(equalizerOn: true, bands: [9]))
        #expect(presets.all.count == 1)
        #expect(presets.all.first?.bands.first == 9)
        #expect(presets.check("more bass") == .builtIn)
        #expect(!presets.save("More Bass", from: mine))
        #expect(presets.check("   ") == .empty)
        #expect(!presets.save("   ", from: mine))
    }

    @Test func theMenuIsNamedAfterTheUsersPreset() {
        let presets = SavedPresets()
        presets.save("Evening", from: mine)
        #expect(TonePresets.name(matching: mine, saved: presets.all) == "Evening")
        var louder = mine
        louder.preamp = 0
        #expect(TonePresets.name(matching: louder, saved: presets.all) == nil)
        var off = mine
        off.equalizerOn = false
        #expect(TonePresets.name(matching: off, saved: presets.all) == nil)
    }
}

@MainActor @Suite struct StatusItemClickTests {
    @Test func aRightOrControlClickAsksForTheMenu() {
        #expect(StatusItemController.asksForMenu(.rightMouseDown, []))
        #expect(StatusItemController.asksForMenu(.leftMouseDown, .control))
        #expect(!StatusItemController.asksForMenu(.leftMouseDown, []))
        #expect(!StatusItemController.asksForMenu(.leftMouseDown, .command))
    }
}
