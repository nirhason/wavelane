import Foundation

/// How the volume slider maps to loudness for software volume.
///
/// The slider gives a position from 0 (bottom) to 1 (top). The audio path
/// multiplies every sample by a *gain* from 0 (silence) to 1 (untouched).
/// Ears hear loudness roughly logarithmically, so the mapping between the two
/// decides how the slider and the volume keys feel:
///
/// - **Linear** (`gain = position`): simplest. Feels wrong: the top half of
///   the slider barely changes anything and the bottom tenth does everything.
/// - **Cubic** (`gain = position³`): the common cheap approximation of
///   loudness. No constants to choose; true silence only at the very bottom.
/// - **dB-linear** (for example −50 dB at the bottom up to 0 dB at the top,
///   `gain = pow(10, dB / 20)`): every key press is the same perceived step.
///   Needs two decisions: how quiet the floor is, and where the curve snaps
///   to true silence (−50 dB is quiet but not silent).
///
/// **Chosen: dB-linear over 40 dB.** With the keyboard's 16 steps, every
/// press is 2.5 dB, the same audible step from top to bottom; halfway is
/// −20 dB, close to how the system's own volume feels. A wider range (50 or
/// 60 dB) would spend the bottom of the slider on levels too quiet to hear
/// on small speakers. Below the lowest key press (1/16) the curve runs
/// straight down, so the very bottom is true silence.
public enum VolumeTaper {
    static let rangeDecibels: Float = 40
    /// Below this position the curve is a straight line to silence.
    static let knee: Float = 1.0 / 16
    static let kneeGain: Float = decibelCurve(knee)

    private static func decibelCurve(_ position: Float) -> Float {
        pow(10, (position - 1) * rangeDecibels / 20)
    }

    /// Slider position 0...1 → linear gain 0...1.
    public static func gain(forSlider position: Float) -> Float {
        let x = min(1, max(0, position))            // also turns NaN into 0
        return x >= knee ? decibelCurve(x) : x / knee * kneeGain
    }

    /// Linear gain 0...1 → slider position 0...1. The inverse of `gain(forSlider:)`.
    public static func slider(forGain gain: Float) -> Float {
        let g = min(1, max(0, gain))
        return g >= kneeGain ? 1 + 20 * log10(g) / rangeDecibels : g / kneeGain * knee
    }
}
