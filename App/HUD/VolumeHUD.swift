import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class VolumeHUDState {
    var level: Float = 0
    var muted = false
    var deviceName = ""
}

struct VolumeHUDView: View {
    static let size = CGSize(width: 240, height: 56)
    static let segments = 16

    let state: VolumeHUDState

    /// How full segment `index` is, 0...1. A fine key press is a quarter segment.
    static func fill(ofSegment index: Int, level: Float) -> Float {
        min(1, max(0, level * Float(segments) - Float(index)))
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Symbols.volume(level: state.level, muted: state.muted))
                .font(.system(size: 18, weight: .medium))
                .frame(width: 26)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 6) {
                Text(state.deviceName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 2) {
                    ForEach(0..<Self.segments, id: \.self) { index in
                        let fill = state.muted ? 0 : Self.fill(ofSegment: index, level: state.level)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.primary.opacity(0.2 + 0.8 * Double(fill)))
                            .frame(height: 5)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Volume")
        .accessibilityValue(state.muted ? "Muted" : "\(Int((state.level * 100).rounded())) percent")
    }
}

/// The small display shown when a volume key is pressed and we are the volume
/// control (the system shows its own only for volumes it controls).
@MainActor
final class VolumeHUD {
    static let visibleFor: Duration = .milliseconds(1200)
    static let bottomOffset: CGFloat = 120

    private let state = VolumeHUDState()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(level: Float, muted: Bool, deviceName: String) {
        state.level = level
        state.muted = muted
        state.deviceName = deviceName

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let screen = NSScreen.main?.frame {
            panel.setFrameOrigin(NSPoint(
                x: screen.midX - VolumeHUDView.size.width / 2, y: screen.minY + Self.bottomOffset
            ))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.visibleFor)
            guard !Task.isCancelled, let panel = self?.panel else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0.25
                panel.animator().alphaValue = 0
                NSAnimationContext.endGrouping()
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            panel.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: VolumeHUDView.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let glass = NSGlassEffectView()
        glass.cornerRadius = VolumeHUDView.size.height / 2
        glass.contentView = NSHostingView(rootView: VolumeHUDView(state: state))
        panel.contentView = glass
        return panel
    }
}
