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
/// Whatever the shape, the tests require: gain(0) == 0, gain(1) == 1, input
/// outside 0...1 is clamped, the curve never decreases, and `slider(forGain:)`
/// is its inverse.
public enum VolumeTaper {
    /// Slider position 0...1 → linear gain 0...1.
    public static func gain(forSlider position: Float) -> Float {
        // TODO(owner): replace this placeholder with the chosen curve.
        position
    }

    /// Linear gain 0...1 → slider position 0...1. The inverse of `gain(forSlider:)`.
    public static func slider(forGain gain: Float) -> Float {
        // TODO(owner): the inverse of the curve above.
        gain
    }
}
