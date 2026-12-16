import AppKit
import AudioEngine
import Foundation
@testable import MenuBarApp
import Testing

@MainActor @Suite struct ShortcutsTests {
    private let optionUp = KeyShortcut(key: .volume(.up), modifiers: .option)
    private let controlRight = KeyShortcut(key: .code(124), modifiers: [.control, .option])

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "ShortcutsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func theStandardOnesAreThereFromTheStart() {
        let shortcuts = Shortcuts()
        #expect(shortcuts.isStandard)
        #expect(shortcuts.action(for: .up, .option) == .nextTarget)
        #expect(shortcuts.action(for: .down, .option) == .previousTarget)
        #expect(shortcuts.action(for: .up, [.option, .shift]) == .volumeUp(fine: true))
        #expect(shortcuts.action(for: .down, [.option, .shift]) == .volumeDown(fine: true))
    }

    @Test func thePlayingAppAndThePanelHaveShortcutsOfTheirOwn() {
        let shortcuts = Shortcuts()
        #expect(shortcuts.action(for: .up, .control) == .playingApp(.up))
        #expect(shortcuts.action(for: .down, .control) == .playingApp(.down))
        #expect(shortcuts.action(for: .mute, .control) == .playingApp(.mute))
        #expect(shortcuts.action(for: .mute, .option) == .togglePanel)
        // No two start out on the same keys, and the settings list them all.
        let all = ShortcutAction.allCases
        #expect(Set(all.map(\.standard)).count == all.count)
        #expect(Set(ShortcutAction.volume + ShortcutAction.playingApp + [.togglePanel]) == Set(all))
    }

    /// Whatever else is held down, a volume key does what it always does.
    @Test func aVolumeKeyThatIsNoShortcutChangesTheVolume() {
        let shortcuts = Shortcuts()
        #expect(shortcuts.action(for: .up, []) == .volumeUp(fine: false))
        #expect(shortcuts.action(for: .down, .shift) == .volumeDown(fine: false))
        #expect(shortcuts.action(for: .mute, .shift) == .mute)
    }

    @Test func aChangedOneIsThereAfterAnotherLaunchAndCanGoBack() throws {
        try withDefaults { defaults in
            let shortcuts = Shortcuts(defaults: defaults)
            #expect(shortcuts.set(controlRight, for: .nextTarget) == nil)
            #expect(shortcuts.set(nil, for: .previousTarget) == nil)
            let later = Shortcuts(defaults: defaults)
            #expect(later[.nextTarget] == controlRight)
            #expect(later[.previousTarget] == nil)
            #expect(later.action(for: .up, .option) == .volumeUp(fine: false))
            later.restoreStandard()
            #expect(Shortcuts(defaults: defaults).isStandard)
        }
    }

    @Test func oneThatCannotBeUsedIsRefusedWithAReason() {
        let shortcuts = Shortcuts()
        #expect(shortcuts.set(KeyShortcut(key: .volume(.up), modifiers: []), for: .nextTarget) == .volumeKeyAlone)
        #expect(shortcuts.set(KeyShortcut(key: .code(0), modifiers: []), for: .nextTarget) == .needsModifier)
        #expect(shortcuts.set(KeyShortcut(key: .code(0), modifiers: .shift), for: .nextTarget) == .needsModifier)
        // ⌘C and its like belong to every app.
        #expect(shortcuts.set(KeyShortcut(key: .code(8), modifiers: .command), for: .nextTarget) == .needsModifier)
        #expect(shortcuts.set(optionUp, for: .previousTarget) == .usedBy(.nextTarget))
        #expect(shortcuts.isStandard)
        // A function key alone types nothing.
        #expect(shortcuts.set(KeyShortcut(key: .code(96), modifiers: []), for: .nextTarget) == nil)
    }

    @Test func oneThatTheSystemRefusesIsNotKept() {
        let shortcuts = Shortcuts()
        shortcuts.onChange = { Set($0.keys) }
        #expect(shortcuts.set(controlRight, for: .nextTarget) == .taken)
        #expect(shortcuts[.nextTarget] == optionUp)
    }

    /// Only ordinary keys are asked of the system.
    @Test func volumeKeysAreNotHandedToTheSystem() {
        let shortcuts = Shortcuts()
        var asked: [[ShortcutAction: KeyShortcut]] = []
        shortcuts.onChange = { asked.append($0); return [] }
        shortcuts.apply()
        _ = shortcuts.set(controlRight, for: .nextTarget)
        #expect(asked == [[:], [.nextTarget: controlRight]])
    }

    @Test func recordingTakesTheNextKeys() {
        let shortcuts = Shortcuts()
        #expect(!shortcuts.volumeKeyPressed(.up, .control))
        shortcuts.record(.nextTarget)
        // One that cannot be used says why, and recording goes on.
        #expect(shortcuts.volumeKeyPressed(.up, []))
        #expect(shortcuts.problem?.what == .volumeKeyAlone)
        #expect(shortcuts.recording == .nextTarget)
        #expect(shortcuts.volumeKeyPressed(.up, [.control, .shift]))
        #expect(shortcuts[.nextTarget] == KeyShortcut(key: .volume(.up), modifiers: [.control, .shift]))
        #expect(shortcuts.recording == nil)
        #expect(shortcuts.problem == nil)

        shortcuts.record(.nextTarget)
        shortcuts.keyPressed(53, [])
        #expect(shortcuts[.nextTarget]?.modifiers == [.control, .shift])
        shortcuts.record(.nextTarget)
        shortcuts.keyPressed(51, [])
        #expect(shortcuts[.nextTarget] == nil)
        #expect(shortcuts.recording == nil)
    }

    @Test func shortcutsAreWrittenAsOnTheKeys() {
        #expect(KeyShortcut.Modifiers([.command, .shift, .option, .control]).symbols == "⌃⌥⇧⌘")
        #expect(KeyNames.name(of: 124) == "→")
        #expect(KeyNames.name(of: 96) == "F5")
        #expect(controlRight.spoken == "Control Option →")
        #expect(KeyNames.name(of: 0).count == 1)
    }
}

/// The order of preferred outputs, in the settings window.
@Suite struct OutputPriorityListTests {
    private func device(_ uid: String, out: Int = 2) -> DeviceInfo {
        DeviceInfo(
            uid: uid, name: uid.capitalized, transport: .usb, outputChannels: out, inputChannels: 0,
            sampleRate: 48_000, hasHardwareOutputVolume: true, hasHardwareInputVolume: false, isAlive: true
        )
    }

    private var devices: [DeviceInfo] { [device("speakers"), device("mic", out: 0), device("dell"), device("airpods")] }

    @Test func preferredOnesAreInOrderAndTheRestAreOffered() {
        let list = OutputPriorityList(priority: ["airpods", "headset"], devices: devices)
        #expect(list.preferred.map(\.name) == ["Airpods", "Not Connected"])
        #expect(list.others.map(\.uid) == ["speakers", "dell"])
    }

    @Test func theOrderChanges() {
        let list = OutputPriorityList(priority: ["a", "b", "c"], devices: [])
        #expect(list.adding("d") == ["a", "b", "c", "d"])
        #expect(list.adding("a") == ["a", "b", "c"])
        #expect(list.removing("b") == ["a", "c"])
        #expect(list.moving("c", to: "a") == ["c", "a", "b"])
        #expect(list.moving("a", to: "c") == ["b", "c", "a"])
        #expect(list.moving("a", by: -1) == ["a", "b", "c"])
        #expect(list.moving("b", by: 1) == ["a", "c", "b"])
        #expect(list.moving("gone", to: "a") == ["a", "b", "c"])
    }
}
