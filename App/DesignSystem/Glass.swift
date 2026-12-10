import AudioEngine
import SwiftUI

/// Sizes and symbols shared by every surface, so the app reads as one piece.
enum Glass {
    static let panelWidth: CGFloat = 340
    static let panelCornerRadius: CGFloat = 26
    /// Gap between the menu bar and the top of the panel.
    static let panelGap: CGFloat = 6
    static let screenMargin: CGFloat = 8
    static let contentPadding: CGFloat = 16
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

    static func device(_ transport: Transport, isInput: Bool) -> String {
        switch transport {
        case .builtIn: isInput ? "mic.fill" : "macmini.fill"
        case .usb: isInput ? "mic.fill" : "cable.connector"
        case .bluetooth: "headphones"
        case .displayPort, .hdmi: "display"
        case .airPlay: "airplayaudio"
        case .virtual, .aggregate: "waveform"
        case .continuity: "iphone"
        case .other: isInput ? "mic.fill" : "hifispeaker.fill"
        }
    }
}
