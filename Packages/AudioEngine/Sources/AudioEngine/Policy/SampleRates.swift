/// Which sample rates to offer for a device. Pure.
public enum SampleRates {
    static let usual: [Double] = [
        8_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000,
        705_600, 768_000,
    ]

    /// A device lists its rates as ranges. A range of one value is that
    /// value; a wider one stands for the usual rates within it.
    static func offered(in ranges: [ClosedRange<Double>]) -> [Double] {
        let rates = ranges.flatMap { range in
            range.lowerBound == range.upperBound ? [range.lowerBound] : usual.filter(range.contains)
        }
        return Set(rates.filter { $0.isFinite && $0 >= 1 }).sorted()
    }

    /// "44.1 kHz", "48 kHz".
    public static func text(_ rate: Double) -> String {
        let tenths = (rate / 100).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths)) kHz" : "\(tenths) kHz"
    }
}
