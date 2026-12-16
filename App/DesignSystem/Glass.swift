import AudioEngine
import SwiftUI

/// Sizes and symbols shared by every surface, so the app reads as one piece.
enum Glass {
    static let panelWidth: CGFloat = 430
    static let panelCornerRadius: CGFloat = 26
    /// Gap between the menu bar and the top of the panel.
    static let panelGap: CGFloat = 6
    static let screenMargin: CGFloat = 8
    static let contentPadding: CGFloat = 16
    /// Clear room around a sheet inside its window. The glass draws its own
    /// soft shadow; in a window of exactly its size that shadow is cut off
    /// into dark square corners.
    static let shadowRoom: CGFloat = 36
    static let transition = Animation.snappy(duration: 0.25)
}

extension View {
    /// The sheet everything is drawn on: Liquid Glass, or a plain surface
    /// when transparency is reduced.
    func glassSheet(in shape: some InsettableShape) -> some View {
        modifier(GlassSheet(shape: shape))
    }
}

private struct GlassSheet<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque

    /// How much of the window colour lies over the glass, so that what is
    /// written on it can be read over a bright or busy page. The owner chose
    /// it from pictures (2026-12-16).
    private static var veil: Double { 0.5 }

    /// With any material on it, the system draws the whole sheet less
    /// blurred: what is behind shows, and the edges bend it. The owner saw
    /// that by accident, when a slider's value appeared, and wants it always
    /// (2026-12-16). There is no documented switch for it, so a speck of
    /// material is kept on the sheet. Should a later macOS stop doing this,
    /// the sheet is plain regular glass.
    private var seeThrough: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(.regularMaterial)
            .opacity(0.01)
            .accessibilityHidden(true)
    }

    func body(content: Content) -> some View {
        if opaque {
            content.background {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            }
        } else {
            content
                .background { seeThrough }
                .background { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(Self.veil)) }
                .glassEffect(.regular, in: shape)
        }
    }
}

/// The look the owner chose (2026-12-15): one quiet sheet of glass and a
/// plain list, thin sliders in the system accent colour.
enum Clear {
    static let accent = Color.accentColor
    /// Small text in the accent colour, drawn towards the text colour: the
    /// plain accent is too light to read at this size on a light sheet.
    static let accentText = Color.accentColor.mix(with: .primary, by: 0.4)
    /// The part of a slider, and the number, above 100%.
    static let boost = Color.orange
    /// A meter near full scale, and one whose sound is being held back.
    static let loud = Color.yellow
    static let clipping = Color.red
    /// Muted, wherever it is.
    static let muted = Color.red
    /// Captions and quiet symbols. Lighter than the system's secondary
    /// colour, which is too faint to read on glass over a bright page.
    static let quiet = Color.primary.opacity(0.75)
    /// Notes beside a row, one step quieter.
    static let faint = Color.primary.opacity(0.62)
}

/// How tall the panel's list of apps may grow before it scrolls.
enum PanelMetrics {
    /// Everything in the panel that is not the list: the system rows, "Add
    /// Application", the dividers, the footer and the padding, with room for
    /// one notice.
    static let chromeHeight: CGFloat = 337
    /// About five rows, however small the screen.
    static let minimumListHeight: CGFloat = 180

    static func maxListHeight(visibleScreenHeight: CGFloat) -> CGFloat {
        guard visibleScreenHeight.isFinite else { return minimumListHeight }
        return max(minimumListHeight, visibleScreenHeight - chromeHeight - Glass.panelGap - Glass.screenMargin)
    }
}

/// What the panel's window tells the view inside it.
@MainActor @Observable
final class PanelLayout {
    var maxListHeight: CGFloat = 520
    /// Whose equaliser is open under its row, one at a time: an app's
    /// identifier, or `ToneEditorChoice.output`.
    var toneEditor: String?
    /// The list of installed apps is showing in place of the mixer.
    var isAddingApp = false
    /// The open equaliser is asking for the name of a new preset.
    var isNamingPreset = false
}

enum Symbols {
    /// The speaker glyph for a level: four steps, plus muted.
    static func volume(level: Float, muted: Bool) -> String {
        if muted { return "speaker.slash.fill" }
        switch level {
        case ...0: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    static func microphone(muted: Bool) -> String {
        muted ? "mic.slash.fill" : "mic.fill"
    }

    /// An input, by how it is connected. Outputs have `OutputKind`.
    static func input(_ transport: Transport) -> String {
        switch transport {
        case .bluetooth: "headphones"
        case .displayPort, .hdmi: "display"
        case .airPlay: "airplayaudio"
        case .virtual, .aggregate: "waveform"
        case .continuity: "iphone"
        case .builtIn, .usb, .other: "mic.fill"
        }
    }
}
