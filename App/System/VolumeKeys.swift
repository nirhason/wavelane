import AudioEngine
import Foundation
import Observation

/// Something the volume keys can turn up and down.
enum VolumeKeyTarget: Codable, Hashable {
    /// Whatever output is in use.
    case mainOutput
    case output(DeviceUID)
    /// An app, by bundle identifier.
    case app(String)
}

/// What a target is called and how loud it is, for the display.
struct VolumeKeyReading: Equatable {
    var name: String
    /// 0...1 for an output, 0...4 for an app.
    var level: Float
    var muted: Bool
}

/// What the volume keys control: the output in use unless something else was
/// chosen from the volume display. The choice ends with the display, or
/// stays, as the user set it.
@MainActor @Observable
final class VolumeKeys {
    /// True: the keys stay with what they last controlled.
    var staysWithLast: Bool {
        didSet {
            defaults?.set(staysWithLast, forKey: Self.staysKey)
            if !staysWithLast { chosen = .mainOutput }
        }
    }
    private(set) var chosen: VolumeKeyTarget = .mainOutput {
        didSet { if staysWithLast { store() } }
    }

    /// The app that a shortcut of its own is turning up or down, for as long
    /// as the display shows it. The keys alone are not put on it.
    private(set) var passing: String?
    /// The apps that are playing, the one that started last at the end.
    @ObservationIgnored private(set) var playing: [String] = []

    @ObservationIgnored private let defaults: UserDefaults?
    private static let staysKey = "volumeKeysStayWithLast"
    private static let chosenKey = "volumeKeysTarget"

    /// Without preferences the choices last as long as this object.
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        staysWithLast = defaults?.bool(forKey: Self.staysKey) ?? false
        if staysWithLast, let data = defaults?.data(forKey: Self.chosenKey),
           let stored = try? JSONDecoder().decode(VolumeKeyTarget.self, from: data) {
            chosen = stored
        }
    }

    func choose(_ target: VolumeKeyTarget) {
        passing = nil
        chosen = target
    }

    func notePlaying(_ apps: [AppState]) {
        let now = apps.filter(\.isPlaying).map(\.id)
        playing = playing.filter(now.contains) + now.filter { !playing.contains($0) }
    }

    /// Turns the display to the app that is playing. False if there is none
    /// to turn it to. The app stays the same while the display is there, so
    /// that a second press never lands on another one.
    func passToPlayingApp(in snapshot: EngineSnapshot, inFront: String?) -> Bool {
        if let passing, Self.canControl(.app(passing), in: snapshot) { return true }
        passing = Self.playingApp(in: snapshot, startedLast: playing, inFront: inFront)
        return passing != nil
    }

    func endPassing() { passing = nil }

    /// The app in front if it is playing; or else the one that started last;
    /// or, in silence, the app in front.
    nonisolated static func playingApp(
        in snapshot: EngineSnapshot, startedLast: [String], inFront: String?
    ) -> String? {
        let possible = startedLast.filter { id in
            canControl(.app(id), in: snapshot) && !snapshot.apps.contains { $0.id == id && $0.hidden }
        }
        if let inFront, possible.contains(inFront) { return inFront }
        if let last = possible.last { return last }
        return inFront.flatMap { canControl(.app($0), in: snapshot) ? $0 : nil }
    }

    /// The display went away.
    func displayClosed() {
        passing = nil
        if !staysWithLast { chosen = .mainOutput }
    }

    private func store() {
        if let data = try? JSONEncoder().encode(chosen) { defaults?.set(data, forKey: Self.chosenKey) }
    }

    /// What the keys control now: the choice, while it can be controlled.
    func target(in snapshot: EngineSnapshot) -> VolumeKeyTarget {
        if let passing, Self.canControl(.app(passing), in: snapshot) { return .app(passing) }
        return Self.canControl(chosen, in: snapshot) ? chosen : .mainOutput
    }
}

extension VolumeKeys {
    nonisolated static func canControl(_ target: VolumeKeyTarget, in snapshot: EngineSnapshot) -> Bool {
        switch target {
        case .mainOutput: return true
        case let .output(uid):
            guard uid != snapshot.output.deviceUID,
                  let volume = snapshot.outputVolumes.first(where: { $0.deviceUID == uid }) else { return false }
            switch volume.control {
            case .hardware: return true
            case .unavailable: return false
            // Ours to set, and heard only in the apps that were sent there.
            case .software:
                return snapshot.capturePermission == .granted
                    && snapshot.apps.contains { $0.outputDeviceUID == uid && $0.isPresent && $0.exclusion == nil }
            }
        case let .app(id):
            guard !snapshot.safeMode, snapshot.capturePermission == .granted,
                  let app = snapshot.apps.first(where: { $0.id == id }) else { return false }
            if case .quarantined = app.status { return false }
            return app.isPresent && app.isControllable && app.exclusion == nil
        }
    }

    /// The outputs to offer, the one in use first.
    nonisolated static func outputs(in snapshot: EngineSnapshot) -> [VolumeKeyTarget] {
        [.mainOutput] + snapshot.outputVolumes.compactMap(\.deviceUID).map(VolumeKeyTarget.output)
            .filter { canControl($0, in: snapshot) }
    }

    /// Everything to offer, in the order of the list.
    nonisolated static func choices(in snapshot: EngineSnapshot, chosen: VolumeKeyTarget) -> [VolumeKeyTarget] {
        outputs(in: snapshot) + apps(in: snapshot, chosen: chosen).map { .app($0.id) }
    }

    /// The one that many places further on, round and round.
    nonisolated static func target(
        _ places: Int, after current: VolumeKeyTarget, in snapshot: EngineSnapshot
    ) -> VolumeKeyTarget {
        let choices = choices(in: snapshot, chosen: current)
        let now = choices.firstIndex(of: current) ?? 0
        return choices[((now + places) % choices.count + choices.count) % choices.count]
    }

    /// Enough for what is playing on most days; more would leave the screen.
    nonisolated static let appLimit = 8

    /// The apps to offer: those that are playing, and the one chosen.
    nonisolated static func apps(in snapshot: EngineSnapshot, chosen: VolumeKeyTarget) -> [AppState] {
        let offered = snapshot.apps.filter {
            ($0.isPlaying || chosen == .app($0.id)) && !$0.hidden && canControl(.app($0.id), in: snapshot)
        }
        let shown = Array(offered.prefix(appLimit))
        guard let current = offered.first(where: { chosen == .app($0.id) }), !shown.contains(current) else { return shown }
        return shown.dropLast() + [current]
    }

    nonisolated static func reading(of target: VolumeKeyTarget, in snapshot: EngineSnapshot) -> VolumeKeyReading {
        func name(_ uid: DeviceUID?) -> String { snapshot.devices.first { $0.uid == uid }?.name ?? "Output" }
        switch target {
        case .mainOutput: break
        case let .output(uid):
            if let volume = snapshot.outputVolumes.first(where: { $0.deviceUID == uid }) {
                return VolumeKeyReading(name: name(uid), level: volume.level, muted: volume.muted)
            }
        case let .app(id):
            if let app = snapshot.apps.first(where: { $0.id == id }) {
                return VolumeKeyReading(name: app.name, level: app.volume, muted: app.muted)
            }
        }
        return VolumeKeyReading(
            name: name(snapshot.output.deviceUID), level: snapshot.output.level, muted: snapshot.output.muted
        )
    }

    /// An app's volume one press on. The keys stop at 100%: more than that
    /// is a boost, which is chosen in the panel and not run into by holding
    /// a key down. An app that is boosted can be turned down from there.
    nonisolated static func stepped(_ volume: Float, by steps: Int, fine: Bool) -> Float {
        let step = Float(steps) * (fine ? Engine.fineStep : Engine.step)
        if volume > 1 { return steps > 0 ? volume : max(1, volume + 4 * step) }
        return min(1, max(0, volume + step))
    }
}
