import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class VolumeHUDState {
    var level: Float = 0
    var muted = false
    var deviceName = ""
}

/// A small pill: glyph, device, one thin bar.
struct VolumeHUDView: View {
    static let size = CGSize(width: 250, height: 56)

    let state: VolumeHUDState

    /// How much of the bar is filled, 0...1.
    static func barFraction(level: Float, muted: Bool) -> CGFloat {
        guard !muted, level.isFinite else { return 0 }
        return CGFloat(min(1, max(0, level)))
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Symbols.volume(level: state.level, muted: state.muted))
                .font(.system(size: 18, weight: .medium))
                .frame(width: 28)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 7) {
                Text(state.deviceName)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.18))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: geometry.size.width * Self.barFraction(level: state.level, muted: state.muted))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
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
                x: screen.midX - VolumeHUDView.size.width / 2 - Glass.shadowRoom,
                y: screen.minY + Self.bottomOffset - Glass.shadowRoom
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
            contentRect: NSRect(
                x: 0, y: 0, width: VolumeHUDView.size.width + 2 * Glass.shadowRoom,
                height: VolumeHUDView.size.height + 2 * Glass.shadowRoom
            ),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass has its own; see `Glass.shadowRoom`.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        panel.contentView = NSHostingView(
            rootView: VolumeHUDView(state: state).glassSheet(in: Capsule()).padding(Glass.shadowRoom)
        )
        return panel
    }
}
