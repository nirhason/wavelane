import AudioCore
import Foundation

/// The shape given to a sound beyond its volume: a ten-band equaliser and
/// the balance between left and right.
public struct Tone: Codable, Sendable, Equatable {
    public static let bandCount = Int(SC_EQ_BANDS)
    /// The most a band or the preamp raises or lowers, in dB.
    public static let maximumDecibels: Float = SC_EQ_MAX_DB
    /// The centre of each band in Hz, lowest first.
    public static let bandFrequencies: [Float] = (0..<UInt32(SC_EQ_BANDS)).map(sc_eq_band_frequency)

    /// Off, the bands are remembered and not heard.
    public var equalizerOn: Bool
    /// One gain in dB for each band, lowest band first. Always ten.
    public var bands: [Float]
    /// A plain gain in dB ahead of the bands.
    public var preamp: Float
    /// -1 is left only, 0 the middle, +1 right only.
    public var balance: Float

    public init(equalizerOn: Bool = false, bands: [Float] = [], preamp: Float = 0, balance: Float = 0) {
        self.equalizerOn = equalizerOn
        self.bands = Array((bands + [Float](repeating: 0, count: Self.bandCount)).prefix(Self.bandCount))
        self.preamp = preamp
        self.balance = balance
    }

    private enum CodingKeys: String, CodingKey {
        case equalizerOn, bands, preamp, balance
    }

    /// A value that is missing or cannot be read is the plain one.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = Tone(
            equalizerOn: (try? container.decodeIfPresent(Bool.self, forKey: .equalizerOn)) ?? false,
            bands: (try? container.decodeIfPresent([Float].self, forKey: .bands)) ?? [],
            preamp: (try? container.decodeIfPresent(Float.self, forKey: .preamp)) ?? 0,
            balance: (try? container.decodeIfPresent(Float.self, forKey: .balance)) ?? 0
        ).sanitized()
    }

    /// True when the equaliser does something as it is set.
    private var equalizerIsHeard: Bool {
        equalizerOn && (preamp != 0 || bands.contains { $0 != 0 })
    }

    /// True when nothing of this is heard.
    public var isFlat: Bool { balance == 0 && !equalizerIsHeard }

    /// Only what is heard: an equaliser that is off, or on and level, is
    /// none at all. Two tones that sound the same come out equal.
    public var applied: Tone {
        equalizerIsHeard ? Tone(equalizerOn: true, bands: bands, preamp: preamp, balance: balance) : Tone(balance: balance)
    }

    /// Values a hand-edited file or a careless caller could carry, brought
    /// back in range. One that is not a number means the plain value.
    func sanitized() -> Tone {
        func decibels(_ value: Float) -> Float {
            value.isNaN ? 0 : min(Self.maximumDecibels, max(-Self.maximumDecibels, value))
        }
        return Tone(
            equalizerOn: equalizerOn, bands: bands.map(decibels), preamp: decibels(preamp),
            balance: balance.isNaN ? 0 : min(1, max(-1, balance))
        )
    }

    /// How much a steady tone of this frequency is raised or lowered, as a
    /// factor: 1 is not at all. For drawing the curve.
    public func response(at frequency: Double, sampleRate: Double = 48_000) -> Float {
        let heard = applied
        guard heard.equalizerOn else { return 1 }
        return heard.bands.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress, pointer.count == Self.bandCount else { return 1 }
            return sc_eq_response(base, heard.preamp, sampleRate, frequency)
        }
    }
}
