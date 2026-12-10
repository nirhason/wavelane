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

    /// The gear menu's "Permissions…" was chosen.
    var onShowPermissions: () -> Void = {}

    init(model: MixerModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.setAccessibilityLabel("Wavelane audio mixer")
        }
        updateIcon(model.snapshot)
        model.onSnapshot = { [weak self] in self?.updateIcon($0) }
    }

    var isPanelVisible: Bool { panel?.isVisible ?? false }
    var panelFrame: NSRect? { isPanelVisible ? panel?.frame : nil }

    @objc private func statusItemClicked() {
        togglePanel()
    }

    func togglePanel() {
        isPanelVisible ? closePanel() : openPanel()
    }

    private func updateIcon(_ snapshot: EngineSnapshot) {
        let name = Symbols.volume(level: snapshot.output.level, muted: snapshot.output.muted)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Output volume")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: Panel

    private func openPanel() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel, size: panel.fittingContentSize)
        panel.makeKeyAndOrderFront(nil)
        statusItem.button?.highlight(true)
        installDismissal()
    }

    private func closePanel() {
        removeDismissal()
        panel?.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    private func makePanel() -> MixerPanel {
        MixerPanel(rootView: MixerView(
            model: model,
            onHeightChange: { [weak self] height in self?.contentHeightChanged(height) },
            onShowPermissions: { [weak self] in
                self?.closePanel()
                self?.onShowPermissions()
            }
        ))
    }

    private func contentHeightChanged(_ height: CGFloat) {
        guard let panel, panel.isVisible, abs(panel.frame.height - height) > 0.5 else { return }
        place(panel, size: NSSize(width: Glass.panelWidth, height: height))
    }

    /// Centres the panel under the icon, 6 pt below the menu bar, and keeps
    /// it on the screen the icon is on.
    private func place(_ panel: NSPanel, size: NSSize) {
        guard let button = statusItem.button, let window = button.window else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? anchor
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + Glass.screenMargin), screen.maxX - size.width - Glass.screenMargin)
        let y = anchor.minY - Glass.panelGap - size.height
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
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
        // Escape.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.closePanel() }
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
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: close
        ))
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
