import AppKit
@testable import MenuBarApp
import Testing

/// The app runs for weeks: what was closed must be gone.
@MainActor @Suite(.serialized) struct ClosedWindowTests {
    private func isGone(_ content: () -> NSViewController?) async -> Bool {
        for _ in 0..<60 where content() != nil { try? await Task.sleep(for: .milliseconds(50)) }
        return content() == nil
    }

    @Test func theSettingsWindowsContentIsLetGoWhenClosed() async {
        let controller = SettingsWindowController(
            model: MixerModel(backend: SampleEngine().backend), loginItem: nil, onShowPermissions: {}, onSaveProfile: {}
        )
        weak var content: NSViewController?
        controller.show(.general)
        content = controller.window?.contentViewController
        #expect(content != nil)
        controller.window?.close()
        #expect(controller.window == nil)
        #expect(await isGone { content })
    }

    @Test func theRoutingWindowsContentIsLetGoWhenClosed() async {
        let controller = RoutingWindowController(model: MixerModel(backend: SampleEngine().backend), defaults: nil)
        weak var content: NSViewController?
        controller.show()
        content = controller.window?.contentViewController
        #expect(content != nil)
        controller.window?.close()
        #expect(controller.window == nil)
        #expect(await isGone { content })
    }

    @Test func thePermissionsWindowsContentIsLetGoWhenClosed() async {
        let controller = OnboardingWindowController(model: MixerModel(backend: SampleEngine().backend))
        weak var content: NSViewController?
        controller.show()
        content = controller.window?.contentViewController
        #expect(content != nil)
        controller.window?.close()
        #expect(controller.window == nil)
        #expect(await isGone { content })
    }
}
