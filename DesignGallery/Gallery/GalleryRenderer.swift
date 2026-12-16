import AppKit
import SwiftUI

/// `--render <folder>`: draws the chosen direction's panel and its open
/// equaliser into picture files without putting anything on screen, then
/// quits. The counterpart of the app's own `--render-panel`, on the same
/// backdrop, so the two can be laid side by side. Liquid Glass needs the
/// screen behind it; the solid surface stands in for it here.
@MainActor
enum GalleryRenderer {
    private static let mixer = SampleMixer()
    private static let meters = SampleMeters()
    private static var windows: [NSWindow] = []

    static func run(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        mixer.showTrouble = false
        mixer.showWaiting = false
        meters.start(with: mixer)
        var jobs: [(NSView, URL)] = []
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let panel = ClearPanel(mixer: mixer, meters: meters).environment(\.simulateReduceTransparency, true)
            jobs.append((host(panel, appearance), folder.appendingPathComponent("gallery-\(name).png")))
            let editor = EQEditor(title: "Music", eq: mixer.apps[0].eq, theme: Clear.theme)
                .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
            jobs.append((host(editor, appearance), folder.appendingPathComponent("gallery-\(name)-equalizer.png")))
        }
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for (editor, device) in [
                (RoutingEditor.list, "stream"), (.cables, "stream"), (.matrix, "stream"),
                (.list, "podcast"), (.cables, "podcast"), (.matrix, "podcast"), (.list, "recorder"),
            ] {
                let routing = SampleRouting(mixer: mixer, meters: meters)
                routing.editor = editor
                routing.selectedID = device
                let view = RoutingWindowView(routing: routing).frame(width: 1000, height: 660)
                    .environment(\.simulateReduceTransparency, true)
                let file = "gallery-routing-\(name)-\(device)-\(editor.rawValue).png"
                jobs.append((host(view, appearance, framed: false), folder.appendingPathComponent(file)))
            }
        }
        // Time for the meters to move.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            for (view, url) in jobs { write(view, to: url) }
            exit(0)
        }
    }

    private static func host(_ content: some View, _ appearance: NSAppearance.Name, framed: Bool = true) -> NSView {
        let hosting = NSHostingView(rootView: content
            .padding(framed ? 24 : 0)
            .background(LinearGradient(
                colors: [Color(red: 0.42, green: 0.55, blue: 0.78), Color(red: 0.78, green: 0.62, blue: 0.68)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 500, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        windows.append(window)
        return hosting
    }

    private static func write(_ view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        view.window?.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        // Two pixels to the point whatever the screen, so small details show.
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
