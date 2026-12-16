import AppKit
import AudioEngine
import Foundation
@testable import MenuBarApp
import SwiftUI
import Testing

@Suite struct DoublePressTests {
    private let start = Date(timeIntervalSince1970: 1000)
    private let place = CGPoint(x: 50, y: 10)

    @Test func twoQuickPressesInOnePlaceAreADoubleClick() {
        var presses = DoublePress()
        let press1 = presses.began(at: place, time: start, interval: 0.5)
        #expect(!press1)
        presses.ended(movedBy: 1)
        let press2 = presses.began(at: CGPoint(x: 52, y: 11), time: start + 0.3, interval: 0.5)
        #expect(press2)
        presses.ended(movedBy: 0)
        // The third press is a new first one.
        let press3 = presses.began(at: place, time: start + 0.5, interval: 0.5)
        #expect(!press3)
    }

    @Test func slowOrDistantPressesAreNot() {
        var presses = DoublePress()
        _ = presses.began(at: place, time: start, interval: 0.5)
        presses.ended(movedBy: 0)
        let press4 = presses.began(at: place, time: start + 0.9, interval: 0.5)
        #expect(!press4)
        presses.ended(movedBy: 0)
        let press5 = presses.began(at: CGPoint(x: 90, y: 10), time: start + 1, interval: 0.5)
        #expect(!press5)
    }

    @Test func aDragIsNotTheFirstHalfOfADoubleClick() {
        var presses = DoublePress()
        _ = presses.began(at: place, time: start, interval: 0.5)
        presses.ended(movedBy: 40)
        let press6 = presses.began(at: place, time: start + 0.2, interval: 0.5)
        #expect(!press6)
    }
}

@Suite struct AppPresentationTests {
    private func app(_ id: String, name: String? = nil, present: Bool = true) -> AppState {
        AppState(
            id: id, name: name ?? id, mainPID: 0, volume: 1, muted: false, pinned: true, hidden: false,
            exclusion: nil, isPlaying: false, isPresent: present, status: .inactive, isControllable: true
        )
    }

    /// An app added before it ever made a sound has only its identifier.
    @Test func anAppWithNoNameGetsItsInstalledOne() {
        let rows = AppPresentation.rows([app("com.x.player")], running: []) { _ in "Player" }
        #expect(rows.map(\.name) == ["Player"])
    }

    @Test func aNameTheEngineKnowsIsKept() {
        let rows = AppPresentation.rows([app("com.x.player", name: "Mine")], running: []) { _ in "Player" }
        #expect(rows.map(\.name) == ["Mine"])
    }

    @Test func anOpenAppIsNotShownAsClosed() {
        let rows = AppPresentation.rows([app("a", present: false), app("b", present: false)], running: ["a"]) { _ in nil }
        #expect(rows.map(\.isPresent) == [true, false])
    }

    @Test func rowsAreInTheOrderOfTheNamesShown() {
        let rows = AppPresentation.rows([app("com.a"), app("com.b", name: "Middle")], running: []) { _ in "Zebra" }
        #expect(rows.map(\.name) == ["Middle", "Zebra"])
    }
}

@Suite struct InstalledAppsTests {
    private func makeApp(_ name: String, id: String, in folder: URL, info: [String: Any] = [:]) throws {
        let contents = folder.appendingPathComponent("\(name).app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist = info.merging(["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }

    @Test func appsAreFoundOneLevelDownToo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try makeApp("Beta", id: "t.beta", in: root)
        try makeApp("Alpha", id: "t.alpha", in: root.appendingPathComponent("Utilities"))
        try makeApp("Beta Copy", id: "t.beta", in: root.appendingPathComponent("Utilities"))
        try makeApp("Service", id: "t.service", in: root, info: ["LSBackgroundOnly": true])
        try makeApp("Us", id: "t.us", in: root)
        let found = InstalledApps.scan([root], excluding: "t.us")
        #expect(Set(found.map(\.id)) == ["t.alpha", "t.beta"])
        #expect(found.map(\.name).sorted() == found.map(\.name))
    }

    @Test func searchIgnoresCaseAndAccents() {
        let url = URL(fileURLWithPath: "/")
        let apps = [InstalledApp(id: "1", name: "Música", url: url), InstalledApp(id: "2", name: "Mail", url: url)]
        #expect(InstalledApps.matching("music", in: apps).map(\.id) == ["1"])
        #expect(InstalledApps.matching("  ", in: apps).count == 2)
        #expect(InstalledApps.matching("xyz", in: apps).isEmpty)
    }
}

/// The panel's window follows its content. Once, the list measured itself by
/// the window it was in: an equaliser opened under an app had no room, and
/// one opened under Output blew the panel up to the height of the screen.
@MainActor @Suite struct PanelHeightTests {
    private final class Heights { var latest: CGFloat = 0 }

    private func height(opening editor: String?, from first: String? = nil) async throws -> CGFloat {
        let layout = PanelLayout()
        layout.maxListHeight = 2000
        layout.toneEditor = first
        let heights = Heights()
        let model = MixerModel(backend: SampleEngine().backend)
        let hosting = NSHostingView(rootView: MixerView(model: model, layout: layout, onHeightChange: { heights.latest = $0 }))
        hosting.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: Glass.panelWidth, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await settle(hosting)
        layout.toneEditor = editor
        try await settle(hosting)
        return heights.latest
    }

    private func settle(_ view: NSView) async throws {
        for _ in 0..<12 {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func anEqualiserAddsItsOwnHeightAndNoMore() async throws {
        let closed = try await height(opening: nil)
        let underApp = try await height(opening: "com.google.Chrome")
        let underOutput = try await height(opening: ToneEditorChoice.output)
        #expect(closed > 300)
        #expect((ToneEditor.height...ToneEditor.height + 20).contains(underApp - closed))
        #expect((MixerView.outputToneHeight...MixerView.outputToneHeight + 20).contains(underOutput - closed))
    }

    @Test func closingItGivesTheRoomBack() async throws {
        let closed = try await height(opening: nil)
        #expect(try await height(opening: nil, from: ToneEditorChoice.output) == closed)
        #expect(try await height(opening: nil, from: "com.google.Chrome") == closed)
    }
}

/// Real mouse events into the real slider.
@MainActor @Suite struct SliderResetTests {
    private final class Box { var position = 0.9 }

    @Test func aDoubleClickPutsTheSliderBack() async throws {
        let box = Box()
        let slider = ClearSlider(
            label: "Test", valueText: "", position: Binding(get: { box.position }, set: { box.position = $0 }),
            boostFrom: 0.7, resetPosition: 0.7
        )
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 216, height: 20),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: slider.frame(width: 216))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))

        func click(_ count: Int) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 188, y: 10), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: count, pressure: 1
                ))
                window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(30))
            }
        }
        try await click(1)
        #expect(abs(box.position - 0.9) < 0.01)
        try await click(2)
        #expect(box.position == 0.7)
    }
}

/// The ring around a slider's thumb, and the keys it stands for.
@MainActor @Suite(.serialized) struct KeyboardFocusTests {
    private func press(_ type: NSEvent.EventType, at point: NSPoint, in panel: NSPanel) async throws {
        panel.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )))
        try await Task.sleep(for: .milliseconds(50))
    }

    private func key(_ code: UInt16, _ character: Int, in panel: NSPanel) async throws {
        let text = String(UnicodeScalar(character)!)
        panel.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code
        )))
        try await Task.sleep(for: .milliseconds(50))
    }

    private final class Box { var position = 0.5 }

    @Test func aClickElsewhereLetsGoOfTheSlider() async throws {
        let box = Box()
        let slider = ClearSlider(
            label: "Test", valueText: "", position: Binding(get: { box.position }, set: { box.position = $0 })
        )
        let panel = MixerPanel(rootView: VStack(spacing: 60) {
            slider.frame(width: 200)
            Color.clear.frame(width: 200, height: 60)
        })
        panel.setFrame(NSRect(x: -20_000, y: -20_000, width: 502, height: 300), display: true)
        panel.orderBack(nil)
        panel.makeKey()
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))

        let onSlider = NSPoint(x: 251, y: 300 - Glass.panelGap - 10)
        let elsewhere = NSPoint(x: 251, y: 300 - Glass.panelGap - 110)

        try await press(.leftMouseDown, at: onSlider, in: panel)
        try await press(.leftMouseUp, at: onSlider, in: panel)
        #expect(!KeyboardUse.shared.isActive)
        let clicked = box.position
        // The arrow keys still work on the slider just clicked.
        try await key(124, NSRightArrowFunctionKey, in: panel)
        #expect(KeyboardUse.shared.isActive)
        #expect(abs(box.position - clicked - 0.02) < 1e-6)

        try await press(.leftMouseDown, at: elsewhere, in: panel)
        try await press(.leftMouseUp, at: elsewhere, in: panel)
        #expect(!KeyboardUse.shared.isActive)
        let left = box.position
        try await key(124, NSRightArrowFunctionKey, in: panel)
        #expect(box.position == left)
    }
}
