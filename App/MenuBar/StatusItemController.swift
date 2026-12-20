import AppKit
import AudioEngine
import SwiftUI

/// Owns the menu-bar icon and the panel under it.
@MainActor
final class StatusItemController {
    private let model: MixerModel
    private let statusItem: NSStatusItem
    private var panel: MixerPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var iconLook: IconLook?
    let layout = PanelLayout()

    private struct IconLook: Equatable {
        var level: Float
        var muted: Bool
        var updateWaits: Bool
    }

    /// Development aid: open with the hidden apps showing.
    var showsHiddenApps = false

    /// A notice's "Permissions…" was chosen.
    var onShowPermissions: () -> Void = {}

    var onShowSettings: () -> Void = {}

    var onShowRouting: () -> Void = {}

    /// The settings, at the page of devices.
    var onShowDevices: () -> Void = {}

    init(model: MixerModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        updateIcon(model.snapshot)
        model.onSnapshot = { [weak self] in self?.updateIcon($0) }
        model.updates?.onCheck = { [weak self] in self?.closePanel() }
        model.updates?.onChange = { [weak self] in self.map { $0.updateIcon($0.model.snapshot) } }
    }

    var isPanelVisible: Bool { panel?.isVisible ?? false }
    var panelFrame: NSRect? { isPanelVisible ? panel?.sheetFrame : nil }

    /// A click opens the panel; a right click, or one with Control held
    /// down, the same menu as the panel's gear.
    @objc private func statusItemClicked() {
        if let event = NSApp.currentEvent, Self.asksForMenu(event.type, event.modifierFlags) {
            showMenu()
        } else {
            togglePanel()
        }
    }

    static func asksForMenu(_ type: NSEvent.EventType, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && modifiers.contains(.control))
    }

    func showMenu() {
        guard let button = statusItem.button else { return }
        closePanel()
        let menu = NSHostingMenu(rootView: SettingsMenu(
            model: model,
            onShowSettings: { [weak self] in self?.onShowSettings() },
            onShowRouting: { [weak self] in self?.onShowRouting() },
            onSaveProfile: { [weak self] in self?.saveProfile() }
        ))
        button.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + Glass.panelGap), in: button)
        button.highlight(false)
    }

    func togglePanel() {
        isPanelVisible ? closePanel() : openPanel()
    }

    private func updateIcon(_ snapshot: EngineSnapshot) {
        // Sixteen steps, like the volume keys: no redraw for a hair's change.
        let level = (snapshot.output.level * 16).rounded() / 16
        let look = IconLook(level: level, muted: snapshot.output.muted, updateWaits: model.updates?.waiting != nil)
        guard look != iconLook else { return }
        iconLook = look
        statusItem.button?.image = MenuBarSymbol.image(level: level, muted: look.muted, dot: look.updateWaits)
        statusItem.button?.setAccessibilityLabel("Wavelane audio mixer" + (look.updateWaits ? ", update available" : ""))
    }

    // MARK: Panel

    private func openPanel() {
        // The panel must stay on the screen the icon is on, however many apps play.
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        layout.maxListHeight = PanelMetrics.maxListHeight(visibleScreenHeight: screen?.visibleFrame.height ?? 800)
        layout.isAddingApp = false
        layout.isNamingPreset = false
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel)
        panel.makeKeyAndOrderFront(nil)
        // Nothing is ringed until a key asks for it.
        panel.makeFirstResponder(nil)
        statusItem.button?.highlight(true)
        installDismissal()
        // The engine listens to what apps are playing, for the meters, only
        // while there is someone to look at them.
        model.send(.setPanelOpen(true))
        model.meters.start()
        // Asks macOS, which may take its time: the panel is there first.
        DispatchQueue.main.async { [model] in model.alertVolume.refresh() }
    }

    private func closePanel() {
        removeDismissal()
        guard isPanelVisible else { return }
        panel?.orderOut(nil)
        statusItem.button?.highlight(false)
        model.meters.stop()
        model.send(.setPanelOpen(false))
    }

    private func makePanel() -> MixerPanel {
        MixerPanel(rootView: MixerView(
            model: model, layout: layout,
            showHidden: showsHiddenApps,
            onHeightChange: { [weak self] height in self?.panel?.sheetHeight = height },
            onShowPermissions: { [weak self] in
                self?.closePanel()
                self?.onShowPermissions()
            },
            onShowSettings: { [weak self] in
                self?.closePanel()
                self?.onShowSettings()
            },
            onShowRouting: { [weak self] in
                self?.closePanel()
                self?.onShowRouting()
            },
            onShowDevices: { [weak self] in
                self?.closePanel()
                self?.onShowDevices()
            },
            onSaveProfile: { [weak self] in self?.saveProfile() },
            onGlass: true
        ))
    }

    func saveProfile() {
        closePanel()
        guard let name = ProfilePrompt.askForName(existing: model.snapshot.profiles) else { return }
        model.send(.saveProfile(name))
    }

    /// Centres the sheet under the icon, 6 pt below the menu bar, and keeps
    /// it on the screen the icon is on.
    private func place(_ panel: MixerPanel) {
        guard let button = statusItem.button, let window = button.window else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        panel.hangSheet(centredAt: anchor.midX, below: anchor.minY, within: screen)
    }

    // MARK: Dismissal

    private func installDismissal() {
        removeDismissal()
        // A click anywhere outside our own windows.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }) {
            monitors.append(monitor)
        }
        // In the clear room around the sheet: outside, as far as anyone can see.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, event.window === panel,
                      !panel.sheetFrame.contains(panel.convertPoint(toScreen: event.locationInWindow)) else { return }
                self.closePanel()
            }
            return event
        }) {
            monitors.append(monitor)
        }
        // Escape: out of the list of apps or the naming of a preset first,
        // then out of the panel.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.layout.isAddingApp {
                    self.layout.isAddingApp = false
                } else if self.layout.isNamingPreset {
                    self.layout.isNamingPreset = false
                } else {
                    self.closePanel()
                }
            }
            return nil
        }) {
            monitors.append(monitor)
        }
        let close: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.closePanel() }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: close
        ))
        // The panel does not make this the active app, so Command-Tab is
        // seen only as another app becoming active. And nobody looks at it
        // once the display sleeps or another user has the screen.
        for name in [
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
        ] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main, using: close
            ))
        }
    }

    private func removeDismissal() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        observers.forEach {
            NotificationCenter.default.removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        observers.removeAll()
    }
}
