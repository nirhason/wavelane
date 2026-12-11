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
    private var routingWindow: NSWindow?
    private lazy var routing = SampleRouting(mixer: mixer, meters: meters)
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
            onShowFullIcon: { [weak self] in self?.showFullIcon() },
            onShowRouting: { [weak self] in self?.showRouting() }
        ))
        mixer.openRouting = { [weak self] in self?.showRouting() }
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window

        menuBarPreview = MenuBarPreview(state: state, mixer: mixer, meters: meters)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// The gallery can be switched from outside with `wavelane-gallery://`
    /// links, for taking screenshots, but only when it was started with
    /// `--automation`. Opened normally, it ignores every such link, so no web
    /// page or other app can drive it.
    private let automation = CommandLine.arguments.contains("--automation")

    func application(_ application: NSApplication, open urls: [URL]) {
        guard automation else { return }
        for url in urls where url.scheme == "wavelane-gallery" {
            state.apply(url, mixer: mixer)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            if value("routing") == "1" { showRouting() }
            if let editor = value("editor").flatMap(RoutingEditor.init(rawValue:)) { routing.editor = editor }
            if let id = value("vdevice"), routing.devices.contains(where: { $0.id == id }) { routing.selectedID = id }
            if let count = value("channels").flatMap(Int.init), [2, 4, 6, 8, 16].contains(count) {
                routing.selected?.setChannels(count)
            }
            if let frame = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "frame" })?.value {
                place(frame.split(separator: ",").compactMap { Double($0) })
            }
            if let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "snapshot" })?.value {
                // After the switches above have been drawn.
                let ofRouting = value("of") == "routing"
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    snapshot(named: name, of: ofRouting ? routingWindow : window)
                }
            }
        }
    }

    /// Moves the window to x, y, width, height, kept to a sensible size and
    /// entirely on a screen.
    private func place(_ parts: [Double]) {
        guard parts.count == 4, parts.allSatisfy(\.isFinite), let window,
              let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let width = min(max(parts[2], window.contentMinSize.width), screen.width)
        let height = min(max(parts[3], window.contentMinSize.height), screen.height)
        let x = min(max(parts[0], screen.minX), screen.maxX - width)
        let y = min(max(parts[1], screen.minY), screen.maxY - height)
        window.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    /// Writes the window's own drawing to the temporary folder as a PNG, for
    /// checking layout. It cannot see what is behind the window, so glass
    /// comes out empty; a real screenshot is the only way to judge that.
    private func snapshot(named name: String, of window: NSWindow?) {
        let safe = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(40))
        guard !safe.isEmpty, let view = window?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WavelaneDesignGallery", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?
            .write(to: folder.appendingPathComponent("\(safe).png"))
    }

    // MARK: Routing window

    /// The routing window in the chosen design, as a real window.
    @objc private func showRouting() {
        if let routingWindow {
            routingWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Routing"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: RoutingWindowHost(state: state, routing: routing))
        window.center()
        window.makeKeyAndOrderFront(nil)
        routingWindow = window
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

        directionMenu.addItem(.separator())
        let routingItem = NSMenuItem(title: "Routing Window", action: #selector(showRouting), keyEquivalent: "r")
        routingItem.target = self
        directionMenu.addItem(routingItem)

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

/// The routing window's content, following the gallery's accessibility switches.
private struct RoutingWindowHost: View {
    let state: GalleryState
    let routing: SampleRouting

    var body: some View {
        RoutingWindowView(routing: routing)
            .environment(\.simulateReduceMotion, state.reduceMotion)
            .environment(\.simulateReduceTransparency, state.reduceTransparency)
    }
}
