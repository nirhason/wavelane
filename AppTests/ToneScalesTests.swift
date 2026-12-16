import AudioEngine
@testable import MenuBarApp
import Testing

/// Where a thumb is for a value, and what value a pointer means.
@Suite struct ToneScalesTests {
    @Test func theTopIsTheMostAndTheBottomTheLeast() {
        #expect(BandScale.decibels(atY: 6, height: 100, inset: 6) == 12)
        #expect(BandScale.decibels(atY: 94, height: 100, inset: 6) == -12)
        #expect(BandScale.decibels(atY: 50, height: 100, inset: 6) == 0)
        // Past either end is the end.
        #expect(BandScale.decibels(atY: -40, height: 100, inset: 6) == 12)
        #expect(BandScale.decibels(atY: 400, height: 100, inset: 6) == -12)
    }

    @Test func valuesComeInHalfDecibels() {
        let value = BandScale.decibels(atY: 31, height: 100, inset: 6)
        #expect(value == (value * 2).rounded() / 2)
        #expect(value > 4 && value < 6)
    }

    @Test func nearTheMiddleIsTheMiddle() {
        #expect(BandScale.decibels(atY: 51.5, height: 100, inset: 6) == 0)
        #expect(BandScale.decibels(atY: 48.5, height: 100, inset: 6) == 0)
        #expect(BandScale.decibels(atY: 44, height: 100, inset: 6) != 0)
    }

    @Test func theThumbIsWhereTheValueIs() {
        #expect(BandScale.y(for: 12, height: 100, inset: 6) == 6)
        #expect(BandScale.y(for: -12, height: 100, inset: 6) == 94)
        #expect(BandScale.y(for: 0, height: 100, inset: 6) == 50)
        // A track with no room for travel does not divide by nothing.
        #expect(BandScale.decibels(atY: 3, height: 10, inset: 6) == 0)
    }

    @Test func bandsAreNamedTheShortWay() {
        #expect(Tone.bandFrequencies.map(BandScale.label) == ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"])
    }

    @Test func gainsAreSpokenWithTheirSign() {
        #expect(BandScale.text(0) == "0 dB")
        #expect(BandScale.text(6) == "+6 dB")
        #expect(BandScale.text(-3.5) == "−3.5 dB")
    }

    @Test func balanceRunsFromLeftToRightAndRestsInTheMiddle() {
        #expect(BalanceScale.balance(at: 0) == -1)
        #expect(BalanceScale.balance(at: 1) == 1)
        #expect(BalanceScale.balance(at: 0.5) == 0)
        #expect(BalanceScale.balance(at: 0.515) == 0)
        #expect(BalanceScale.balance(at: 0.75) == 0.5)
        #expect(BalanceScale.position(of: -1) == 0)
        #expect(BalanceScale.position(of: 0.5) == 0.75)
        #expect(BalanceScale.text(0) == "Centre")
        #expect(BalanceScale.text(-0.3) == "30% left")
        #expect(BalanceScale.text(1) == "100% right")
    }

    /// A switch that was turned on must light the mark, even at level bands.
    @Test func theMarkFollowsTheSwitch() {
        #expect(!Tone().isSwitchedOn)
        #expect(Tone(equalizerOn: true).isSwitchedOn)
        #expect(!Tone(equalizerOn: false, bands: [3]).isSwitchedOn)
        #expect(Tone(balance: 0.3).isSwitchedOn)
    }

    @Test func everyPresetIsTenBandsInRange() {
        #expect(TonePresets.all.first?.name == "Flat")
        #expect(TonePresets.all.first?.bands == [Float](repeating: 0, count: 10))
        #expect(Set(TonePresets.all.map(\.name)).count == TonePresets.all.count)
        for preset in TonePresets.all {
            #expect(preset.bands.count == Tone.bandCount)
            #expect(preset.bands.allSatisfy { abs($0) <= Tone.maximumDecibels })
        }
    }

    @Test func thePresetThatMatchesIsFound() {
        let bass = TonePresets.all[1]
        #expect(TonePresets.name(matching: Tone(equalizerOn: true, bands: bass.bands)) == bass.name)
        #expect(TonePresets.name(matching: Tone(equalizerOn: true, bands: [1, 2, 3])) == nil)
    }

    // MARK: Keyboard

    @Test func anArrowKeyMovesABandHalfADecibel() {
        #expect(BandScale.nudged(0, by: 1) == 0.5)
        #expect(BandScale.nudged(3, by: -1) == 2.5)
        #expect(BandScale.nudged(-0.5, by: 1) == 0)
    }

    @Test func arrowKeysStopAtTheEnds() {
        #expect(BandScale.nudged(12, by: 1) == 12)
        #expect(BandScale.nudged(-11.75, by: -1) == -12)
    }

    // MARK: Which equaliser is open

    private func app(_ id: String, exclusion: ExclusionReason? = nil, controllable: Bool = true) -> AppState {
        AppState(
            id: id, name: id, mainPID: 1, volume: 1, muted: false, pinned: false, hidden: false,
            exclusion: exclusion, isPlaying: true, isPresent: true, status: .inactive, isControllable: controllable
        )
    }

    @Test func theEqualiserStaysOpenWhileItsAppHasARow() {
        #expect(ToneEditorChoice.kept("a", among: [app("a"), app("b")], outputAvailable: true) == "a")
        #expect(ToneEditorChoice.kept(nil, among: [app("a")], outputAvailable: true) == nil)
    }

    /// The output's own equaliser is one more choice, open for as long as
    /// the output in use can have one.
    @Test func theOutputsEqualiserStaysOpenWhileTheOutputCanHaveOne() {
        let output = ToneEditorChoice.output
        #expect(ToneEditorChoice.kept(output, among: [], outputAvailable: true) == output)
        #expect(ToneEditorChoice.kept(output, among: [app("a")], outputAvailable: false) == nil)
        // No app can be mistaken for it.
        #expect(ToneEditorChoice.kept(output, among: [app(output)], outputAvailable: false) == nil)
    }

    /// An app that went away must not come back later with its equaliser
    /// already open.
    @Test func theEqualiserClosesForGoodWhenItsAppLeaves() {
        #expect(ToneEditorChoice.kept("a", among: [app("b")], outputAvailable: true) == nil)
        #expect(ToneEditorChoice.kept("a", among: [], outputAvailable: true) == nil)
    }

    @Test func theEqualiserClosesWhenItsAppCanNoLongerBeChanged() {
        #expect(ToneEditorChoice.kept("a", among: [app("a", exclusion: .user)], outputAvailable: true) == nil)
        #expect(ToneEditorChoice.kept("a", among: [app("a", controllable: false)], outputAvailable: true) == nil)
    }
}
