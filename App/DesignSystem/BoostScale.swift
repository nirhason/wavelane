import Foundation

/// Where an app's volume sits along its slider: 0…100% takes most of the
/// travel, 100…400% the rest. What a volume sounds like is the engine's
/// business (`BoostMapping`); this is only the place of the thumb.
enum BoostScale {
    /// The fraction of the travel where 100% sits.
    static let unity = 0.7
    /// How close to `unity` a position is taken to mean exactly 100%. An app
    /// at 100% is one we do not touch at all, so it must be easy to return to.
    static let stickiness = 0.015

    static func volume(at position: Double) -> Float {
        guard position.isFinite else { return 1 }
        let p = min(1, max(0, position))
        if abs(p - unity) < stickiness { return 1 }
        let value = p <= unity ? p / unity : 1 + 3 * (p - unity) / (1 - unity)
        return Float((value * 100).rounded() / 100)
    }

    static func position(of volume: Float) -> Double {
        guard volume.isFinite else { return unity }
        let v = Double(min(4, max(0, volume)))
        return v <= 1 ? v * unity : unity + (v - 1) / 3 * (1 - unity)
    }
}

enum Percent {
    static func text(_ value: Float) -> String {
        guard value.isFinite else { return "0%" }
        return "\(Int((value * 100).rounded()))%"
    }
}
