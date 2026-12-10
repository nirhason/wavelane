// Throwaway spike: does Liquid Glass render inside a borderless, non-activating
// NSPanel (the kind a menu-bar mixer uses)? Shows two variants side by side.
import AppKit
import SwiftUI

struct GlassDemoView: View {
    let title: String
    @State private var volume = 0.6
    @State private var appVolume = 0.8

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Speakers", systemImage: "hifispeaker.fill") {}.buttonStyle(.glass)
                    Button("Pin", systemImage: "pin.fill") {}.buttonStyle(.glassProminent)
                }
            }
            ForEach(["Music", "Safari", "Podcasts"], id: \.self) { name in
                HStack(spacing: 10) {
                    Image(systemName: "app.fill").font(.title2).foregroundStyle(.secondary)
                    Text(name).frame(width: 70, alignment: .leading)
                    Slider(value: $appVolume)
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary)
                }
            }
            HStack {
                Image(systemName: "speaker.wave.3.fill")
                Slider(value: $volume)
            }
            .padding(12)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
        }
        .padding(18)
        .frame(width: 340)
    }
}

@MainActor
enum GlassScenario {
    static var panels: [NSPanel] = []

    static func makePanel(origin: NSPoint, content: NSView) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: 340, height: 300)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        panel.orderFrontRegardless()
        return panel
    }

    static func run(seconds: Double) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let top = screen.maxY - 360

        // Variant A: AppKit NSGlassEffectView as the panel's backing surface.
        let glass = NSGlassEffectView()
        glass.cornerRadius = 26
        glass.contentView = NSHostingView(rootView: GlassDemoView(title: "A · NSGlassEffectView backing"))
        panels.append(makePanel(origin: NSPoint(x: screen.minX + 80, y: top), content: glass))

        // Variant B: pure SwiftUI glassEffect as the root background.
        let swiftUIRoot = GlassDemoView(title: "B · SwiftUI glassEffect root")
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
        panels.append(makePanel(origin: NSPoint(x: screen.minX + 460, y: top), content: NSHostingView(rootView: swiftUIRoot)))

        let frames = panels.map { NSStringFromRect($0.frame) }
        let outPath = options["out"] ?? NSTemporaryDirectory() + "spikelab.json"
        let data = try? JSONSerialization.data(withJSONObject: ["scenario": "glass", "frames": frames])
        try? data?.write(to: URL(fileURLWithPath: outPath))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
    }
}
