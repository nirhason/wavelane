import AudioEngine
@testable import MenuBarApp
import Testing

/// How a level meter moves: up at once, down gently.
@Suite struct MeterBallisticsTests {
    private let frame = 1.0 / 30

    @Test func theScaleRunsFromMinus48DecibelsToFullScale() {
        #expect(MeterBallistics.position(forPeak: 1) == 1)
        #expect(MeterBallistics.position(forPeak: 0) == 0)
        #expect(MeterBallistics.position(forPeak: 0.003) == 0)                    // below -48 dB
        #expect(abs(MeterBallistics.position(forPeak: 0.0631) - 0.5) < 0.001)     // -24 dB
    }

    @Test func yellowBeginsSixDecibelsUnderFullScale() {
        #expect(abs(MeterBallistics.position(forPeak: 0.5012) - MeterBallistics.loudFrom) < 0.001)
    }

    @Test func louderThanFullScaleStillFillsTheBarAndNoMore() {
        #expect(MeterBallistics.position(forPeak: 3.9) == 1)
    }

    @Test func aBrokenSampleReadsAsSilence() {
        #expect(MeterBallistics.position(forPeak: .nan) == 0)
        #expect(MeterBallistics.position(forPeak: -.infinity) == 0)
        #expect(MeterBallistics.position(forPeak: .infinity) == 1)
    }

    @Test func itRisesAtOnce() {
        let next = MeterBallistics.next(.silent, level: MeterLevel(peak: 1), elapsed: frame)
        #expect(next.position == 1)
    }

    @Test func itFallsThreeQuartersOfTheBarInASecond() {
        var reading = MeterReading(position: 1)
        reading = MeterBallistics.next(reading, level: .silent, elapsed: frame)
        #expect(abs(reading.position - (1 - 0.75 / 30)) < 1e-9)
        for _ in 1..<30 { reading = MeterBallistics.next(reading, level: .silent, elapsed: frame) }
        #expect(abs(reading.position - 0.25) < 1e-6)
    }

    @Test func itNeverFallsBelowEmpty() {
        var reading = MeterReading(position: 0.01)
        for _ in 0..<5 { reading = MeterBallistics.next(reading, level: .silent, elapsed: frame) }
        #expect(reading == .silent)
    }

    @Test func aQuieterSoundDoesNotPullItDownFasterThanTheFall() {
        let reading = MeterBallistics.next(MeterReading(position: 1), level: MeterLevel(peak: 0.0631), elapsed: frame)
        #expect(abs(reading.position - (1 - 0.75 / 30)) < 1e-9)
    }

    /// A session that has gone (the app quit, the panel's meter stopped)
    /// reads as nothing at all; the bar still falls rather than vanishing.
    @Test func aMeterThatIsGoneFallsLikeSilence() {
        let reading = MeterBallistics.next(MeterReading(position: 0.5), level: nil, elapsed: frame)
        #expect(abs(reading.position - (0.5 - 0.75 / 30)) < 1e-9)
    }

    @Test func aBoostBeingHeldBackShowsAsLimited() {
        let reading = MeterBallistics.next(.silent, level: MeterLevel(peak: 0.98, limiterReduction: 0.7), elapsed: frame)
        #expect(reading.limited)
    }

    @Test func anUntouchedLimiterDoesNotShow() {
        let reading = MeterBallistics.next(.silent, level: MeterLevel(peak: 1, limiterReduction: 1), elapsed: frame)
        #expect(!reading.limited)
    }

    /// One held-back peak lasts a few thousandths of a second; the mark has
    /// to stay long enough to be seen.
    @Test func theLimitedMarkStaysForAThirdOfASecond() {
        var reading = MeterBallistics.next(.silent, level: MeterLevel(peak: 0.98, limiterReduction: 0.7), elapsed: frame)
        for _ in 0..<8 { reading = MeterBallistics.next(reading, level: MeterLevel(peak: 0.5), elapsed: frame) }
        #expect(reading.limited)
        for _ in 0..<3 { reading = MeterBallistics.next(reading, level: MeterLevel(peak: 0.5), elapsed: frame) }
        #expect(!reading.limited)
    }

    @Test func aLongPauseBetweenReadsDoesNotBreakIt() {
        let reading = MeterBallistics.next(MeterReading(position: 1, limitHold: 0.3), level: .silent, elapsed: 60)
        #expect(reading == .silent)
        #expect(MeterBallistics.next(MeterReading(position: 1), level: .silent, elapsed: -3).position == 1)
    }
}
