import AudioEngine
import CoreGraphics

extension Tone {
    /// Whether the panel marks it as on: the equaliser is switched on, level
    /// or not, or the balance is off the middle. The engine's `isFlat` says
    /// whether there is anything to hear; a switch that was turned on and a
    /// mark that stays off would contradict each other.
    var isSwitchedOn: Bool { equalizerOn || balance != 0 }
}

/// A band's slider: up is louder, the middle is no change.
enum BandScale {
    /// Closer to no change than this, in dB, is no change: the middle is
    /// easy to come back to.
    static let snap: Float = 0.75

    /// The gain a pointer at this height means. `inset` is how far inside
    /// the ends the thumb's travel stops.
    static func decibels(atY y: CGFloat, height: CGFloat, inset: CGFloat) -> Float {
        let travel = height - inset * 2
        guard travel > 0 else { return 0 }
        let along = min(1, max(0, (y - inset) / travel))
        let exact = Tone.maximumDecibels * Float(1 - 2 * along)
        if abs(exact) < snap { return 0 }
        return (exact * 2).rounded() / 2
    }

    /// An arrow key: half a decibel a press, stopping at the ends.
    static func nudged(_ decibels: Float, by steps: Int) -> Float {
        let moved = ((decibels + Float(steps) * 0.5) * 2).rounded() / 2
        return min(Tone.maximumDecibels, max(-Tone.maximumDecibels, moved))
    }

    /// Where the thumb's centre is for this gain.
    static func y(for decibels: Float, height: CGFloat, inset: CGFloat) -> CGFloat {
        let travel = max(0, height - inset * 2)
        let along = CGFloat((Tone.maximumDecibels - decibels) / (2 * Tone.maximumDecibels))
        return inset + travel * min(1, max(0, along))
    }

    /// "125", "1k", "16k".
    static func label(_ frequency: Float) -> String {
        frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))"
    }

    /// "+6 dB", "0 dB", "−3.5 dB".
    static func text(_ decibels: Float) -> String {
        guard decibels != 0 else { return "0 dB" }
        let size = abs(decibels)
        let number = size == size.rounded() ? String(Int(size)) : String(format: "%.1f", size)
        return "\(decibels > 0 ? "+" : "−")\(number) dB"
    }
}

/// Which equaliser is open: one app's, under its row, or the output's own.
enum ToneEditorChoice {
    /// The choice that stands for the output's own equaliser. No bundle
    /// identifier has a space in it.
    static let output = "the output"

    /// The choice, as long as that app still has a row that can be
    /// changed. An app that leaves the list takes the choice with it, so
    /// that it does not come back later with its equaliser already open.
    /// The output's own stays for as long as the output can have one.
    static func kept(_ id: String?, among apps: [AppState], outputAvailable: Bool) -> String? {
        guard let id else { return nil }
        if id == output { return outputAvailable ? id : nil }
        guard let app = apps.first(where: { $0.id == id }) else { return nil }
        return app.exclusion == nil && app.isControllable ? id : nil
    }
}

/// The balance slider: left to right, at rest in the middle.
enum BalanceScale {
    static let snap: Float = 0.04

    static func balance(at position: Double) -> Float {
        let exact = Float(min(1, max(0, position)) * 2 - 1)
        if abs(exact) < snap { return 0 }
        return (exact * 100).rounded() / 100
    }

    static func position(of balance: Float) -> Double {
        Double(min(1, max(-1, balance)) + 1) / 2
    }

    static func text(_ balance: Float) -> String {
        guard balance != 0 else { return "Centre" }
        return "\(Int((abs(balance) * 100).rounded()))% \(balance < 0 ? "left" : "right")"
    }
}

/// A named setting of the bands and the preamp.
struct TonePreset: Codable, Equatable {
    let name: String
    let bands: [Float]
    let preamp: Float

    init(name: String, bands: [Float], preamp: Float = 0) {
        func kept(_ decibels: Float) -> Float {
            decibels.isFinite ? min(Tone.maximumDecibels, max(-Tone.maximumDecibels, decibels)) : 0
        }
        self.name = name
        self.bands = Tone(bands: bands).bands.map(kept)
        self.preamp = kept(preamp)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decode(String.self, forKey: .name),
            bands: try container.decode([Float].self, forKey: .bands),
            preamp: try container.decode(Float.self, forKey: .preamp)
        )
    }
}

/// A few shapes to start from. Plain ones, of our own making.
enum TonePresets {
    static let all: [TonePreset] = [
        TonePreset(name: "Flat", bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        TonePreset(name: "More Bass", bands: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        TonePreset(name: "Less Bass", bands: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        TonePreset(name: "More Treble", bands: [0, 0, 0, 0, 0, 0, 2, 4, 5, 6]),
        TonePreset(name: "Clear Voices", bands: [-3, -2, -1, 0, 2, 4, 4, 2, 0, -1]),
        TonePreset(name: "Quiet Listening", bands: [6, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
    ]

    /// The preset whose bands these are, if the equaliser is on and at one.
    /// The user's own come first: they gave it that name.
    static func name(matching tone: Tone, saved: [TonePreset] = []) -> String? {
        guard tone.equalizerOn else { return nil }
        return (saved + all).first { $0.bands == tone.bands && $0.preamp == tone.preamp }?.name
    }
}
