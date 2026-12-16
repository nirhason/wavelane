import AudioEngine
import Foundation
import Observation

/// The user's own equaliser settings, by name, kept in the app's preferences
/// so that every app and the output can use them. The balance is not part of
/// one: it belongs to where somebody sits, not to a sound.
@MainActor @Observable
final class SavedPresets {
    private(set) var all: [TonePreset] = []

    @ObservationIgnored private let defaults: UserDefaults?
    private static let key = "equalizerPresets"
    static let nameLimit = 40

    /// Without preferences they last as long as this object (sample data).
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode([TonePreset].self, from: data) else { return }
        all = stored
    }

    enum NameCheck: Equatable {
        case empty
        /// One of the presets that come with the app is called that.
        case builtIn
        /// One of the user's own is; saving puts the new one in its place.
        case replaces
        case new
    }

    func check(_ typed: String) -> NameCheck {
        let name = Self.cleaned(typed)
        if name.isEmpty { return .empty }
        if TonePresets.all.contains(where: { Self.same($0.name, name) }) { return .builtIn }
        return all.contains { Self.same($0.name, name) } ? .replaces : .new
    }

    /// False, and nothing is saved, for a name that cannot be used.
    @discardableResult
    func save(_ typed: String, from tone: Tone) -> Bool {
        let preset = TonePreset(name: Self.cleaned(typed), bands: tone.bands, preamp: tone.preamp)
        switch check(typed) {
        case .empty, .builtIn: return false
        case .replaces: all = all.map { Self.same($0.name, preset.name) ? preset : $0 }
        case .new:
            all.append(preset)
            all.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        store()
        return true
    }

    func delete(_ name: String) {
        all.removeAll { $0.name == name }
        store()
    }

    private func store() {
        guard let defaults, let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.key)
    }

    private static func cleaned(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        one.compare(other, options: [.caseInsensitive]) == .orderedSame
    }
}
