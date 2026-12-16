import AppKit
import SwiftUI

/// The routing window: where virtual devices are made, fed and listened to.
@MainActor
final class RoutingWindowController: NSObject, NSWindowDelegate {
    static let size = NSSize(width: 1000, height: 660)
    static let minimumSize = NSSize(width: 900, height: 600)

    private let model: MixerModel
    private let defaults: UserDefaults?
    private(set) var routing: RoutingModel?
    private(set) var window: NSWindow?

    /// Without `defaults`, nothing is remembered.
    init(model: MixerModel, defaults: UserDefaults?) {
        self.model = model
        self.defaults = defaults
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        // As in `OnboardingWindowController.show`.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // The name is a field; it is not what one came to type in.
        window.makeFirstResponder(nil)
        model.routingMeters.start()
    }

    private func makeWindow() -> NSWindow {
        let routing = RoutingModel(mixer: model, defaults: defaults)
        self.routing = routing
        let hosting = NSHostingController(rootView: RoutingView(routing: routing))
        hosting.sizingOptions = []
        let window = KeyClosingWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "Routing"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.size)
        window.center()
        if defaults != nil { window.setFrameAutosaveName("Routing") }
        window.delegate = self
        return window
    }

    /// The driver may just have been installed, or a permission given.
    func windowDidBecomeKey(_ notification: Notification) { model.send(.lookAtRouting) }

    /// Meters that nobody can see are not read.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        if window.occlusionState.contains(.visible) { model.routingMeters.start() } else { model.routingMeters.stop() }
    }

    func windowWillClose(_ notification: Notification) {
        // A name that is still being typed is meant.
        window?.makeFirstResponder(nil)
        model.routingMeters.stop()
        // As in `SettingsWindowController`: made afresh next time.
        let closing = window
        window = nil
        routing = nil
        DispatchQueue.main.async {
            closing?.delegate = nil
            closing?.contentViewController = nil
        }
    }
}
