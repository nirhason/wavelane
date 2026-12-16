import AudioCore
import Foundation

/// What evens out one model of headphones: a few filters and a preamp, as
/// AutoEq and similar projects publish them for each model.
public struct HeadphoneCorrection: Codable, Sendable, Equatable {
    public struct Filter: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case peak, lowShelf, highShelf
        }

        public var kind: Kind
        /// In Hz.
        public var frequency: Float
        /// In dB.
        public var gain: Float
        public var q: Float

        public init(kind: Kind, frequency: Float, gain: Float, q: Float) {
            self.kind = kind
            self.frequency = frequency
            self.gain = gain
            self.q = q
        }

        var isUsable: Bool {
            frequency.isFinite && gain.isFinite && q.isFinite
                && (1...100_000).contains(frequency) && (0.01...100).contains(q)
                && abs(gain) <= HeadphoneCorrection.maximumDecibels
        }

        var core: sc_filter {
            let kind = switch kind {
            case .peak: SC_FILTER_PEAK
            case .lowShelf: SC_FILTER_LOW_SHELF
            case .highShelf: SC_FILTER_HIGH_SHELF
            }
            return sc_filter(kind: kind, frequency: frequency, gain_db: gain, q: q)
        }
    }

    public static let filterLimit = Int(SC_CORRECTION_FILTERS)
    public static let maximumDecibels: Float = SC_CORRECTION_MAX_DB
    static let nameLimit = 80

    /// The model of headphones, for people.
    public var name: String
    /// A plain gain in dB ahead of the filters.
    public var preamp: Float
    public var filters: [Filter]
    /// Off, it is remembered and not heard.
    public var isOn: Bool

    public init(name: String, preamp: Float, filters: [Filter], isOn: Bool = true) {
        self.name = name
        self.preamp = preamp
        self.filters = filters
        self.isOn = isOn
    }

    /// Whether there is anything to hear.
    public var isHeard: Bool { isOn && (preamp != 0 || filters.contains { $0.gain != 0 }) }

    /// As it is kept, or nil for one that says nothing that can be used.
    func sanitized() -> HeadphoneCorrection? {
        var copy = self
        copy.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.nameLimit))
        if copy.name.isEmpty { copy.name = "Headphones" }
        copy.preamp = preamp.isFinite ? min(Self.maximumDecibels, max(-Self.maximumDecibels, preamp)) : 0
        copy.filters = Array(filters.filter(\.isUsable).prefix(Self.filterLimit))
        return copy.filters.isEmpty ? nil : copy
    }

    /// How much a steady tone of this frequency is raised or lowered, as a
    /// factor: 1 is not at all.
    public func response(at frequency: Double, sampleRate: Double = 48_000) -> Float {
        sc_correction_response(filters.map(\.core), UInt32(filters.count), preamp, sampleRate, frequency)
    }
}

/// Reads a correction from the text form that Equalizer APO introduced and
/// AutoEq calls "ParametricEQ.txt":
///
///     Preamp: -6.1 dB
///     Filter 1: ON PK Fc 105 Hz Gain 5.5 dB Q 0.70
///
/// Strict on purpose. A file that asks for something this app cannot do is
/// refused whole: a correction with a part missing would be worse than none.
public enum CorrectionFile {
    public enum Problem: Error, Equatable, Sendable {
        /// There is no filter in it.
        case notACorrection
        /// It has a filter of a kind this app does not have.
        case unsupportedFilter
        case tooManyFilters
        /// A number is missing, or makes no sense.
        case unreadable
    }

    /// No such file comes near this; a larger one is something else.
    public static let sizeLimit = 64 * 1024

    public static func read(_ text: String, name: String) throws(Problem) -> HeadphoneCorrection {
        var preamp: Float = 0
        var filters: [HeadphoneCorrection.Filter] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0.isWhitespace || $0 == ":" }).map { $0.lowercased() }
            guard let first = words.first, !first.hasPrefix("#") else { continue }
            switch first {
            case "preamp":
                guard words.count > 1, let value = number(words[1]), abs(value) <= HeadphoneCorrection.maximumDecibels else {
                    throw .unreadable
                }
                preamp += value
            case "filter":
                if let filter = try filter(words) { filters.append(filter) }
            case "graphiceq", "convolution", "include", "copy", "delay":
                throw .unsupportedFilter
            case "channel" where words.dropFirst() != ["all"]:
                // One side corrected apart from the other.
                throw .unsupportedFilter
            default:
                continue
            }
        }
        guard !filters.isEmpty else { throw .notACorrection }
        guard filters.count <= HeadphoneCorrection.filterLimit else { throw .tooManyFilters }
        return HeadphoneCorrection(name: name, preamp: preamp, filters: filters)
    }

    /// The model's name from the file's: "Sony WH-1000XM5 ParametricEQ.txt".
    public static func name(ofFile file: String) -> String {
        var name = (file as NSString).deletingPathExtension
        for ending in ["ParametricEQ", "Parametric EQ"] where name.lowercased().hasSuffix(ending.lowercased()) {
            name.removeLast(ending.count)
        }
        return name.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-_")))
    }

    /// nil for one that is switched off, or that changes nothing.
    private static func filter(_ words: [String]) throws(Problem) -> HeadphoneCorrection.Filter? {
        guard let state = words.firstIndex(where: { $0 == "on" || $0 == "off" }) else { throw .unreadable }
        guard words[state] == "on" else { return nil }
        guard words.count > state + 1 else { throw .unreadable }
        let kind: HeadphoneCorrection.Filter.Kind
        switch words[state + 1] {
        case "pk", "peq", "modal": kind = .peak
        case "lsc", "lsq": kind = .lowShelf
        case "hsc", "hsq": kind = .highShelf
        case "none": return nil
        // Among them LS and HS, whose frequency means the shelf's corner.
        default: throw .unsupportedFilter
        }
        func value(after word: String) -> Float? {
            guard let index = words.firstIndex(of: word), words.count > index + 1 else { return nil }
            return number(words[index + 1])
        }
        guard let frequency = value(after: "fc"), let gain = value(after: "gain"), let q = value(after: "q") else {
            throw .unreadable
        }
        let filter = HeadphoneCorrection.Filter(kind: kind, frequency: frequency, gain: gain, q: q)
        guard filter.isUsable else { throw .unreadable }
        return gain == 0 ? nil : filter
    }

    /// Some programs write "-6,1".
    private static func number(_ word: String) -> Float? {
        Float(word.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite ? $0 : nil }
    }
}
