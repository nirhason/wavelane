import AppKit
import Observation
import SwiftUI

/// "Try it in the menu bar": puts the chosen direction's symbol in the real
/// menu bar, at its real size, and opens that direction's panel under it.
/// Still sample data only.
@MainActor
final class MenuBarPreview {
    private let state: GalleryState
    private let mixer: SampleMixer
    private let meters: SampleMeters
    private var item: NSStatusItem?
    private var panel: NSPanel?
    private var shownDirection: Direction?
    private var clickMonitor: Any?

    init(state: GalleryState, mixer: SampleMixer, meters: SampleMeters) {
        self.state = state
        self.mixer = mixer
        self.meters = meters
        track()
    }

    /// Follows the gallery's switches and the sample output level.
    private func track() {
        withObservationTracking {
            sync()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    private func sync() {
        guard state.showInMenuBar else {
            closePanel()
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        let item = self.item ?? makeItem()
        self.item = item
        let symbol = DirectionSymbol(direction: state.direction, level: mixer.outputLevel, muted: mixer.outputMuted)
            .foregroundStyle(.black)
        let renderer = ImageRenderer(content: symbol)
        renderer.scale = 3
        if let image = renderer.nsImage {
            image.size = SymbolCanvas<EmptyView>.size
            image.isTemplate = true
            item.button?.image = image
        }
        if shownDirection != state.direction { closePanel() }
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.toolTip = "Wavelane Design Gallery (sample)"
        item.button?.setAccessibilityLabel("Wavelane design sample")
        return item
    }

    @objc private func clicked() {
        if panel?.isVisible == true { closePanel() } else { openPanel() }
    }

    private func openPanel() {
        guard let button = item?.button, let buttonWindow = button.window else { return }
        let content = DirectionPanel(direction: state.direction, mixer: mixer, meters: meters)
            .padding(12)
            .environment(\.simulateReduceMotion, state.reduceMotion)
            .environment(\.simulateReduceTransparency, state.reduceTransparency)
        let hosting = NSHostingView(rootView: content)
        let size = hosting.fittingSize

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentView = hosting

        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen?.visibleFrame ?? .zero
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: anchor.minY - size.height + 6))
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
        shownDirection = state.direction

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.closePanel() }
        }
    }

    private func closePanel() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        shownDirection = nil
    }
}
