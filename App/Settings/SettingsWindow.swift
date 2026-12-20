import AppKit
import SwiftUI

/// A menu-bar app has no menus to carry ⌘W.
final class KeyClosingWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // By its place on the keyboard, so that it works in any language.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.keyCode == 13 {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The settings window, opened from the gear's menu and the menu-bar icon's.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: MixerModel
    private let loginItem: LoginItem?
    private let onShowPermissions: () -> Void
    private let onSaveProfile: () -> Void
    private let navigation = SettingsNavigation()
    private(set) var window: NSWindow?

    init(
        model: MixerModel, loginItem: LoginItem?, onShowPermissions: @escaping () -> Void, onSaveProfile: @escaping () -> Void
    ) {
        self.model = model
        self.loginItem = loginItem
        self.onShowPermissions = onShowPermissions
        self.onSaveProfile = onSaveProfile
    }

    func show(_ page: SettingsPage? = nil) {
        // It may have been changed in System Settings since.
        loginItem?.refresh()
        model.updates?.refresh()
        if let page { navigation.page = page }
        let window = self.window ?? makeWindow()
        if !window.isVisible { window.center() }
        self.window = window
        showTitle()
        // As in `OnboardingWindowController.show`.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let window = KeyClosingWindow(contentViewController: NSHostingController(rootView: SettingsView(
            model: model, navigation: navigation, loginItem: loginItem,
            onShowPermissions: onShowPermissions, onSaveProfile: onSaveProfile,
            onPageChange: { [weak self] in self?.showTitle() }
        )))
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.setContentSize(SettingsView.size)
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    private func showTitle() { window?.title = navigation.page.title }

    func windowDidResignKey(_ notification: Notification) { model.shortcuts.cancelRecording() }

    func windowWillClose(_ notification: Notification) {
        model.shortcuts.cancelRecording()
        // Made afresh next time: a window that is kept goes on working unseen.
        // Let go of once it has finished closing.
        let closing = window
        window = nil
        DispatchQueue.main.async {
            closing?.delegate = nil
            // AppKit may hold on to the window itself; what works is in here.
            closing?.contentViewController = nil
        }
    }
}
