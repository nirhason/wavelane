#if DEBUG
import AppKit
import AudioEngine
import SwiftUI

/// Development aid (`--sample-data --render-panel <folder>`): draws the
/// panel, the volume display and the menu-bar icon into picture files
/// without putting anything on screen, then quits. Liquid Glass needs the
/// screen behind it, so a plain sheet stands in for it here.
@MainActor
enum PanelRenderer {
    static func run(model: MixerModel, folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.meters.start()
        model.routingMeters.start()
        model.alertVolume.refresh()
        let installed = InstalledApps.scan([URL(fileURLWithPath: "/System/Applications")])
        var windows: [NSWindow] = []
        var jobs: [(NSView, URL)] = []
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for hidden in [false, true] {
                let view = sheet(MixerView(model: model, showHidden: hidden), radius: Glass.panelCornerRadius)
                jobs.append((host(view, appearance, &windows), folder.appendingPathComponent("panel-\(name)\(hidden ? "-hidden" : "").png")))
            }
            // An app's equaliser, open under its row.
            let equalizer = sheet(
                MixerView(model: model, layout: layout(toneEditor: "com.google.Chrome")), radius: Glass.panelCornerRadius
            )
            jobs.append((host(equalizer, appearance, &windows), folder.appendingPathComponent("panel-\(name)-equalizer.png")))
            // The output's own equaliser, open under the Output row.
            let outputEqualizer = sheet(
                MixerView(model: model, layout: layout(toneEditor: ToneEditorChoice.output)), radius: Glass.panelCornerRadius
            )
            jobs.append((host(outputEqualizer, appearance, &windows), folder.appendingPathComponent("panel-\(name)-output-equalizer.png")))
            // Every app on the Mac, to pin from.
            let adding = PanelLayout()
            adding.isAddingApp = true
            let picker = sheet(
                MixerView(model: model, layout: adding, sampleInstalledApps: installed), radius: Glass.panelCornerRadius
            )
            jobs.append((host(picker, appearance, &windows), folder.appendingPathComponent("panel-\(name)-add.png")))
            // A short screen: the list scrolls, and asking for the hidden
            // apps brings them into view.
            let short = PanelLayout()
            short.maxListHeight = 200
            let scrolled = sheet(MixerView(model: model, layout: short, showHidden: true), radius: Glass.panelCornerRadius)
            jobs.append((host(scrolled, appearance, &windows), folder.appendingPathComponent("panel-\(name)-short.png")))
            // The volume display, with its list open. Real glass does not
            // show in these pictures, so both stand on one plain sheet.
            let state = VolumeHUDState()
            state.isChoosing = true
            let hud = sheet(
                VolumeHUDView(model: model, state: state, onToggleList: {}, onChoose: { _ in }), radius: 28
            )
            jobs.append((host(hud, appearance, &windows), folder.appendingPathComponent("hud-\(name).png")))
            // The routing window, each editor, beside the gallery's pictures.
            for (editor, device) in routingPictures {
                let routing = RoutingModel(mixer: model)
                routing.editor = editor
                routing.selectedID = device
                let view = host(
                    RoutingView(routing: routing, onGlass: false)
                        .frame(width: RoutingWindowController.size.width, height: RoutingWindowController.size.height),
                    appearance, &windows
                )
                jobs.append((view, folder.appendingPathComponent("routing-\(name)-\(device)-\(editor.rawValue).png")))
            }
            // What the drawing does not show: no driver yet, a wide device
            // with an interface of many inputs, and nothing made.
            let bare = RoutingModel(mixer: MixerModel(backend: SampleEngine(driver: .missing).backend))
            let wide = RoutingModel(mixer: MixerModel(backend: SampleEngine().backend))
            let empty = RoutingModel(mixer: MixerModel(backend: SampleEngine(driver: .missing).backend))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                for id in ["stream", "podcast", "recorder"] { empty.removeDevice(id) }
                wide.change("stream") { $0.channels = 64 }
                wide.add(RoutingSource(
                    kind: .input, reference: "interface", name: "Interface", channels: 8,
                    links: RoutingWords.destinations(sourceChannels: 8, deviceChannels: 64)[0]
                ), to: "stream")
                wide.click(.source(id: "input:interface", channel: 2), in: "stream")
            }
            for (title, routing, editor) in [
                ("no-driver", bare, RoutingEditor.list), ("empty", empty, .list), ("wide-matrix", wide, .matrix),
            ] {
                routing.editor = editor
                let view = host(
                    RoutingView(routing: routing, onGlass: false)
                        .frame(width: RoutingWindowController.size.width, height: RoutingWindowController.size.height),
                    appearance, &windows
                )
                jobs.append((view, folder.appendingPathComponent("routing-\(name)-\(title).png")))
            }
            let cables = host(
                RoutingCableEditor(routing: wide, device: VirtualDevice(id: "stream", name: "Wide", channels: 8, sources: [
                    RoutingSource(kind: .input, reference: "interface", name: "Interface", channels: 8,
                                  links: RoutingWords.destinations(sourceChannels: 8, deviceChannels: 8)[0]),
                    RoutingSource(kind: .app, reference: "com.apple.Music", name: "Music", muted: true,
                                  links: RoutingSource.firstLinks(channels: 2, into: 8)),
                ])).padding(20).frame(width: 760).background(Color(nsColor: .windowBackgroundColor)),
                appearance, &windows
            )
            jobs.append((cables, folder.appendingPathComponent("routing-\(name)-wide-cables.png")))
            jobs.append((host(symbols, appearance, &windows), folder.appendingPathComponent("symbols-\(name).png")))
        }
        // Time for the sample data to arrive, what it moved to settle, and
        // the meters to move.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            for (view, url) in jobs { write(view, to: url) }
            _ = windows
            exit(0)
        }
    }

    private static let routingPictures: [(RoutingEditor, String)] = [
        (.list, "stream"), (.cables, "stream"), (.matrix, "stream"),
        (.list, "podcast"), (.cables, "podcast"), (.matrix, "podcast"), (.list, "recorder"),
    ]

    private static func layout(toneEditor: String) -> PanelLayout {
        let layout = PanelLayout()
        layout.toneEditor = toneEditor
        layout.maxListHeight = 900
        return layout
    }

    static func sheet(_ content: some View, radius: CGFloat) -> some View {
        content
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
            .padding(24)
            .background(LinearGradient(
                colors: [Color(red: 0.42, green: 0.55, blue: 0.78), Color(red: 0.78, green: 0.62, blue: 0.68)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
    }

    /// The menu-bar icon at a few volumes and muted, six times its size.
    private static var symbols: some View {
        HStack(spacing: 18) {
            ForEach([Float(0), 0.5, 1], id: \.self) { level in
                Image(nsImage: MenuBarSymbol.image(level: level, muted: false))
                    .renderingMode(.template).interpolation(.high).resizable()
                    .frame(width: 22 * 6, height: 18 * 6)
            }
            Image(nsImage: MenuBarSymbol.image(level: 0.5, muted: true))
                .renderingMode(.template).interpolation(.high).resizable()
                .frame(width: 22 * 6, height: 18 * 6)
            HStack(spacing: 14) {
                Image(nsImage: MenuBarSymbol.image(level: 0.6, muted: false)).renderingMode(.template)
                Image(nsImage: MenuBarSymbol.image(level: 0.6, muted: true)).renderingMode(.template)
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
        }
        .foregroundStyle(.primary)
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    static func host(_ view: some View, _ appearance: NSAppearance.Name, _ windows: inout [NSWindow]) -> NSView {
        let hosting = NSHostingView(rootView: view)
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

    static func write(_ view: NSView, to url: URL) {
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        view.window?.setContentSize(size)
        view.frame = NSRect(origin: .zero, size: size)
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
#endif
