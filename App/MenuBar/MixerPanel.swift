import AppKit
import SwiftUI

/// The panel that drops from the menu-bar icon: borderless, backed by Liquid
/// Glass, and able to become key without activating the app, so its controls
/// draw as active while the user's own app stays in front.
final class MixerPanel: NSPanel {
    private let hosting: NSHostingView<AnyView>

    init(rootView: some View) {
        hosting = NSHostingView(rootView: AnyView(rootView))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Glass.panelWidth, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        animationBehavior = .utilityWindow

        let glass = NSGlassEffectView()
        glass.cornerRadius = Glass.panelCornerRadius
        glass.contentView = hosting
        contentView = glass
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The size the content wants right now.
    var fittingContentSize: NSSize {
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }
}
