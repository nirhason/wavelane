import Foundation
import Observation

/// Made-up levels that move like sound, so the meters can be judged alive.
/// Kept apart from `SampleMixer` so that only the meters redraw 30 times a
/// second, not the whole panel.
@MainActor @Observable
final class SampleMeters {
    static let historyLength = 56

    /// 0…1 for each app, after its volume and mute.
    private(set) var levels: [String: Double] = [:]
    /// Highest recent level for each app, falling slowly.
    private(set) var peaks: [String: Double] = [:]
    /// The last couple of seconds for each app, oldest first.
    private(set) var history: [String: [Double]] = [:]
    private(set) var output = 0.0
    private(set) var input = 0.0
    /// The same couple of seconds for the system output and input.
    private(set) var outputHistory = Array(repeating: 0.0, count: SampleMeters.historyLength)
    private(set) var inputHistory = Array(repeating: 0.0, count: SampleMeters.historyLength)

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var time = 0.0
    @ObservationIgnored private var seeds: [String: Double] = [:]
    @ObservationIgnored private weak var mixer: SampleMixer?

    func start(with mixer: SampleMixer) {
        self.mixer = mixer
        for (index, app) in mixer.apps.enumerated() {
            seeds[app.id] = Double(index) * 7.31
            history[app.id] = Array(repeating: 0, count: Self.historyLength)
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func level(of app: SampleApp) -> Double { levels[app.id] ?? 0 }
    func peak(of app: SampleApp) -> Double { peaks[app.id] ?? 0 }
    func history(of app: SampleApp) -> [Double] { history[app.id] ?? [] }

    private func tick() {
        guard let mixer else { return }
        time += 1.0 / 30
        var sum = 0.0
        for app in mixer.apps {
            let raw = Self.sample(app.sound, at: time + (seeds[app.id] ?? 0))
            // Roughly what the listener gets: quieter below 100%, hotter above.
            let gain = app.volume <= 1 ? pow(app.volume, 0.7) : 1 + (app.volume - 1) * 0.22
            let target = app.muted ? 0 : min(1, raw * gain)
            let previous = levels[app.id] ?? 0
            // Rise at once, fall gently: how a meter reads.
            let level = target > previous ? target : previous * 0.82 + target * 0.18
            levels[app.id] = level
            peaks[app.id] = max(level, (peaks[app.id] ?? 0) - 0.012)
            var line = history[app.id] ?? []
            line.append(level)
            if line.count > Self.historyLength { line.removeFirst(line.count - Self.historyLength) }
            history[app.id] = line
            if !app.excluded { sum += level * level }
        }
        let mix = min(1, sqrt(sum) * 0.8)
        output = mixer.outputMuted ? 0 : mix * pow(mixer.outputLevel, 0.6)
        let voice = Self.sample(.speech, at: time + 3.3)
        input = mixer.inputMuted ? 0 : voice * pow(mixer.inputLevel, 0.6) * 0.8
        outputHistory.append(output)
        outputHistory.removeFirst()
        inputHistory.append(input)
        inputHistory.removeFirst()
    }

    /// A believable loudness, 0…1, for a kind of sound at a moment.
    private static func sample(_ sound: SampleSound, at t: Double) -> Double {
        func wobble(_ speed: Double, _ phase: Double = 0) -> Double { (sin(t * speed + phase) + 1) / 2 }
        let jitter = Double.random(in: -0.06...0.06)
        switch sound {
        case .music:
            let beat = pow(1 - (t * 2).truncatingRemainder(dividingBy: 1), 2.2)
            return clamp(0.42 + 0.3 * beat + 0.18 * wobble(0.7) + jitter)
        case .video:
            return clamp(0.25 + 0.35 * wobble(1.9) * wobble(0.43, 1) + 0.2 * wobble(5.1) + jitter)
        case .speech:
            let talking = wobble(0.55) > 0.32
            let syllable = wobble(9.5) * wobble(3.1, 2)
            return talking ? clamp(0.2 + 0.6 * syllable + jitter) : clamp(0.02 + jitter * 0.3)
        case .bursts:
            let ping = (t / 3.7).truncatingRemainder(dividingBy: 1)
            return ping < 0.08 ? clamp(0.7 - ping * 6 + jitter) : 0
        case .silent:
            return 0
        }
    }

    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
