@testable import MenuBarApp
import Testing

/// Where an app's volume sits along its slider: up to 100% takes most of the
/// travel, the boost up to 400% the rest.
@Suite struct BoostScaleTests {
    @Test func theEndsAreSilenceAndFourTimes() {
        #expect(BoostScale.volume(at: 0) == 0)
        #expect(BoostScale.volume(at: 1) == 4)
        #expect(BoostScale.position(of: 0) == 0)
        #expect(BoostScale.position(of: 4) == 1)
    }

    @Test func oneHundredPercentSitsAtSeventyPercentOfTheTravel() {
        #expect(BoostScale.position(of: 1) == BoostScale.unity)
        #expect(BoostScale.unity == 0.7)
        #expect(BoostScale.volume(at: 0.7) == 1)
    }

    @Test func belowUnityTheTravelIsEven() {
        #expect(BoostScale.volume(at: 0.35) == 0.5)
        #expect(abs(BoostScale.position(of: 0.5) - 0.35) < 1e-9)
    }

    @Test func aboveUnityTheRestCoversThreeHundredPercent() {
        #expect(BoostScale.volume(at: 0.85) == 2.5)
        #expect(abs(BoostScale.position(of: 2.5) - 0.85) < 1e-9)
    }

    /// An app at exactly 100% is one this app does not touch at all, so it
    /// has to be easy to come back to.
    @Test func closeToUnityLandsOnUnity() {
        #expect(BoostScale.volume(at: 0.69) == 1)
        #expect(BoostScale.volume(at: 0.712) == 1)
        #expect(BoostScale.volume(at: 0.68) < 1)
        #expect(BoostScale.volume(at: 0.72) > 1)
    }

    @Test func volumesComeInWholePercents() {
        #expect(BoostScale.volume(at: 0.3333) == 0.48)
    }

    @Test func nonsenseIsHeldInRange() {
        #expect(BoostScale.volume(at: -1) == 0)
        #expect(BoostScale.volume(at: 7) == 4)
        #expect(BoostScale.volume(at: .nan) == 1)
        #expect(BoostScale.position(of: -2) == 0)
        #expect(BoostScale.position(of: 9) == 1)
        #expect(BoostScale.position(of: .nan) == BoostScale.unity)
    }

    @Test func percentText() {
        #expect(Percent.text(0) == "0%")
        #expect(Percent.text(0.626) == "63%")
        #expect(Percent.text(4) == "400%")
        #expect(Percent.text(.nan) == "0%")
    }
}
