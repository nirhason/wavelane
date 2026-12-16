import AppKit
import SwiftUI

/// The panel that drops from the menu-bar icon: a borderless, see-through
/// window, able to become key without activating the app, so its controls
/// draw as active while the user's own app stays in front. What is seen is
/// the sheet of glass that `MixerView` draws at the window's top; around it the
/// window is clear, with room for the glass's own shadow.
final class MixerPanel: NSPanel {
    /// Clear room beside and under the sheet. Above it there is only the gap
    /// to the menu bar, so that the window never lies over the menu bar.
    static let insets = EdgeInsets(
        top: Glass.panelGap, leading: Glass.shadowRoom, bottom: Glass.shadowRoom, trailing: Glass.shadowRoom
    )

    init(rootView: some View) {
        let hosting = NSHostingView(rootView: AnyView(
            rootView
                .padding(Self.insets)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        ))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Glass.panelWidth, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        animationBehavior = .utilityWindow

        // The content has no say in the window's size.
        hosting.sizingOptions = []
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// A click anywhere lets go of the control that had the arrow keys; one
    /// on a slider then takes them for itself. A field being typed in keeps
    /// them, so that an app can be picked and the search go on.
    override func sendEvent(_ event: NSEvent) {
        KeyboardUse.shared.noticed(event.type)
        if event.type == .leftMouseDown || event.type == .rightMouseDown, !(firstResponder is NSText) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }

    /// How tall the sheet is, as it last said.
    var sheetHeight: CGFloat = 0

    /// Hangs the sheet under a point of the menu bar. The window reaches to
    /// the bottom of the screen and stays that size while it is open: what
    /// opens in the panel then only moves the sheet, and never the window,
    /// which would pull the sheet along with it. Clicks go through the part
    /// that is clear.
    func hangSheet(centredAt middle: CGFloat, below top: CGFloat, within screen: NSRect) {
        let width = Glass.panelWidth
        var x = middle - width / 2
        x = min(max(x, screen.minX + Glass.screenMargin), screen.maxX - width - Glass.screenMargin)
        setFrame(NSRect(
            x: x - Self.insets.leading, y: screen.minY,
            width: width + Self.insets.leading + Self.insets.trailing, height: max(240, top - screen.minY)
        ), display: true)
    }

    /// Where the sheet is on the screen.
    var sheetFrame: NSRect {
        NSRect(
            x: frame.minX + Self.insets.leading, y: frame.maxY - Self.insets.top - sheetHeight,
            width: Glass.panelWidth, height: sheetHeight
        )
    }
}
