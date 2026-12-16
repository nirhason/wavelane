import AudioEngine
import Foundation
import Observation

/// What one meter shows right now.
struct MeterReading: Equatable {
    /// 0…1 along the bar.
    var position = 0.0
    /// Seconds the "boost is being held back" mark still has to show.
    var limitHold = 0.0

    var limited: Bool { limitHold > 0 }

    static let silent = MeterReading()
}

/// How a level meter moves: up at once, down gently. Pure.
enum MeterBallistics {
    /// The quietest level that still shows; the bar's left end.
    static let floorDecibels = -48.0
    /// Where the bar turns yellow: 6 dB under full scale.
    static let loudFrom = 1 - 6 / -floorDecibels
    /// Bar lengths per second: a full bar empties in a second and a third.
    static let fallPerSecond = 0.75
    static let limitHoldSeconds = 0.3
    /// A limiter gain below this counts as holding the boost back.
    static let limitedBelow: Float = 0.99

    static func position(forPeak peak: Float) -> Double {
        guard !peak.isNaN, peak > 0 else { return 0 }
        let decibels = 20 * log10(Double(peak))
        return min(1, max(0, (decibels - floorDecibels) / -floorDecibels))
    }

    /// `level` is what was measured since the previous read, or nil when the
    /// session is gone.
    static func next(_ previous: MeterReading, level: MeterLevel?, elapsed: Double) -> MeterReading {
        let time = elapsed.isFinite ? max(0, elapsed) : 0
        let fresh = position(forPeak: level?.peak ?? 0)
        var reading = MeterReading(
            position: max(fresh, previous.position - fallPerSecond * time),
            limitHold: max(0, previous.limitHold - time)
        )
        if let level, level.limiterReduction < limitedBelow { reading.limitHold = limitHoldSeconds }
        // Rounding must not leave a hair of a bar, or of a mark, behind.
        if reading.position < 1e-6 { reading.position = 0 }
        if reading.limitHold < 1e-6 { reading.limitHold = 0 }
        return reading
    }
}

/// The panel's meters. Kept apart from `MixerModel` so that only the meter
/// hairlines redraw thirty times a second, not the rows around them.
@MainActor @Observable
final class MeterModel {
    static let interval = 1.0 / 30

    private(set) var readings: [String: MeterReading] = [:]

    @ObservationIgnored private let source: @Sendable () -> [String: MeterLevel]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick = ContinuousClock.now

    init(source: @escaping @Sendable () -> [String: MeterLevel]) {
        self.source = source
    }

    func reading(_ key: String) -> MeterReading { readings[key] ?? .silent }

    /// Runs only while the panel is on screen.
    func start() {
        guard timer == nil else { return }
        lastTick = .now
        // Throw away whatever piled up while nobody was looking.
        _ = source()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // `.common`, so the meters keep moving while a slider is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if !readings.isEmpty { readings = [:] }
    }

    private func tick() {
        let now = ContinuousClock.now
        let elapsed = lastTick.duration(to: now)
        lastTick = now
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
        let levels = source()
        var next: [String: MeterReading] = [:]
        for key in Set(levels.keys).union(readings.keys) {
            let reading = MeterBallistics.next(readings[key] ?? .silent, level: levels[key], elapsed: seconds)
            if reading != .silent { next[key] = reading }
        }
        // Nothing playing, nothing to redraw.
        if next != readings { readings = next }
    }
}
