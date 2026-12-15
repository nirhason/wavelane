import Foundation

/// How an app's volume, 0% to 400%, maps to gain.
///
/// Up to 100% an app's slider is the same curve as the output volume
/// (`VolumeTaper`), so the two feel alike. Above 100% there is a choice:
///
/// - **Straight** (`250%` multiplies by 2.5): the label is the multiplier. The
///   first notch above 100% is then a big jump in loudness and the last one a
///   small one, the opposite of how the slider feels below 100%.
/// - **Equal loudness steps** (every 100% adds the same number of decibels):
///   each notch is the same audible step, and the top still means four times.
///
/// **Chosen: equal loudness steps, +4 dB per 100%, ×4 (+12 dB) at 400%.**
/// It also treats the limiter kindly: most of the range (up to 250%, ×2) only
/// asks for 6 dB, which quiet material such as a soft-spoken video takes
/// without the limiter acting at all. Only the last stretch pushes loud
/// material hard into it, where its work becomes audible as pumping.
public enum BoostMapping {
    /// The highest volume an app can be given: 400%.
    public static let maximum: Float = 4

    /// Volume 0...4 (1 = 100%) → linear gain 0...4.
    public static func gain(forVolume volume: Float) -> Float {
        let v = min(maximum, max(0, volume))        // also turns NaN into 0
        guard v > 1 else { return VolumeTaper.gain(forSlider: v) }
        return pow(maximum, (v - 1) / (maximum - 1))
    }
}
