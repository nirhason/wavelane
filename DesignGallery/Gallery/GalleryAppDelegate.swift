import AppKit
import SwiftUI

/// The design gallery: a window over the real desktop showing each direction
/// with sample data. It has no audio code and never touches the real app.
@MainActor
final class GalleryAppDelegate: NSObject, NSApplicationDelegate {
    private let state = GalleryState()
    private let mixer = SampleMixer()
    private let meters = SampleMeters()
    private var window: NSWindow?
    private var iconWindow: NSWindow?
    private var menuBarPreview: MenuBarPreview?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        meters.start(with: mixer)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Wavelane Design Gallery"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // See-through, so glass is judged over the real desktop.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 1100, height: 720)
        window.contentView = NSHostingView(rootView: GalleryView(
            state: state, mixer: mixer, meters: meters,
            onShowFullIcon: { [weak self] in self?.showFullIcon() }
        ))
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window

        menuBarPreview = MenuBarPreview(state: state, mixer: mixer, meters: meters)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "wavelane-gallery" {
            state.apply(url, mixer: mixer)
            if let frame = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "frame" })?.value {
                let parts = frame.split(separator: ",").compactMap { Double($0) }
                if parts.count == 4 {
                    window?.setFrame(NSRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]), display: true)
                }
            }
            if let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "snapshot" })?.value {
                // After the switches above have been drawn.
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    snapshot(named: name)
                }
            }
        }
    }

    /// Writes the window's own drawing to the temporary folder as a PNG, for
    /// checking layout. It cannot see what is behind the window, so glass
    /// comes out empty; a real screenshot is the only way to judge that.
    private func snapshot(named name: String) {
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        guard !safe.isEmpty, let view = window?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WavelaneDesignGallery", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: folder.appendingPathComponent("\(safe).png"))
    }

    // MARK: Full-size icon

    private func showFullIcon() {
        let direction = state.direction
        let side: CGFloat = 1024
        let window = iconWindow ?? NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: side, height: side),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = "\(direction.name): app icon, 1024 px"
        window.contentView = NSHostingView(rootView:
            DirectionIcon(direction: direction, size: side / (window.screen?.backingScaleFactor ?? 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(40)
        )
        window.center()
        window.makeKeyAndOrderFront(nil)
        iconWindow = window
    }

    // MARK: Menu

    private func makeMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Design Gallery", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let directionItem = NSMenuItem()
        let directionMenu = NSMenu(title: "Direction")
        for direction in Direction.allCases {
            let item = NSMenuItem(
                title: direction.name, action: #selector(chooseDirection(_:)), keyEquivalent: "\(direction.rawValue)"
            )
            item.tag = direction.rawValue
            item.target = self
            directionMenu.addItem(item)
        }
        directionItem.submenu = directionMenu
        main.addItem(directionItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        return main
    }

    @objc private func chooseDirection(_ sender: NSMenuItem) {
        if let direction = Direction(rawValue: sender.tag) { state.direction = direction }
    }
}
