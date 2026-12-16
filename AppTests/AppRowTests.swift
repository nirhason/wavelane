import AudioEngine
import CoreGraphics
@testable import MenuBarApp
import Testing

@Suite struct AppRowTests {
    private func app(
        _ id: String, pinned: Bool = false, hidden: Bool = false, exclusion: ExclusionReason? = nil,
        controllable: Bool = true
    ) -> AppState {
        AppState(
            id: id, name: id, mainPID: 1, volume: 1, muted: false, pinned: pinned, hidden: hidden,
            exclusion: exclusion, isPlaying: true, isPresent: true, status: .inactive, isControllable: controllable
        )
    }

    // MARK: Sections

    @Test func appsAreSplitIntoPinnedTheRestAndHidden() {
        let sections = AppSections([app("a"), app("b", pinned: true), app("c", hidden: true), app("d")])
        #expect(sections.pinned.map(\.id) == ["b"])
        #expect(sections.regular.map(\.id) == ["a", "d"])
        #expect(sections.hidden.map(\.id) == ["c"])
    }

    /// Hiding is the stronger wish: a hidden app is out of sight wherever it was.
    @Test func aPinnedAppThatIsHiddenIsHidden() {
        let sections = AppSections([app("a", pinned: true, hidden: true)])
        #expect(sections.pinned.isEmpty)
        #expect(sections.hidden.map(\.id) == ["a"])
    }

    @Test func theOrderOfTheEngineIsKept() {
        let sections = AppSections([app("z"), app("m"), app("a")])
        #expect(sections.regular.map(\.id) == ["z", "m", "a"])
    }

    @Test func noAppsNoSections() {
        #expect(AppSections([]).isEmpty)
        #expect(!AppSections([app("a", hidden: true)]).isEmpty)
    }

    // MARK: Why a row has no slider

    @Test func anAppThatCanBeControlledHasNoNote() {
        #expect(AppRowNote(app("a")) == nil)
    }

    @Test func anAppLeftAloneSaysWhy() {
        #expect(AppRowNote(app("a", exclusion: .conferencing)) == .conferencing)
        #expect(AppRowNote(app("a", exclusion: .proAudio)) == .proAudio)
        #expect(AppRowNote(app("a", exclusion: .user)) == .user)
    }

    @Test func anAppOnAnOutputWeCannotWorkOnSaysSo() {
        #expect(AppRowNote(app("a", controllable: false)) == .unsupportedOutput)
    }

    /// Being left alone is the user's (or our) choice and the more useful
    /// thing to say; the output only matters once that choice is undone.
    @Test func leftAloneIsSaidBeforeTheOutput() {
        #expect(AppRowNote(app("a", exclusion: .user, controllable: false)) == .user)
    }

    @Test func everyNoteHasWordsAndASymbol() {
        for note in [AppRowNote.conferencing, .proAudio, .user, .unsupportedOutput] {
            #expect(!note.text.isEmpty)
            #expect(!note.help.isEmpty)
            #expect(!note.symbol.isEmpty)
        }
    }
}

/// How tall the list of apps may grow before it scrolls.
@Suite struct PanelMetricsTests {
    /// The whole panel has to stay on the screen it hangs from.
    @Test func theListTakesWhatTheScreenLeaves() {
        let list = PanelMetrics.maxListHeight(visibleScreenHeight: 900)
        #expect(list == 900 - PanelMetrics.chromeHeight - Glass.panelGap - Glass.screenMargin)
        #expect(list + PanelMetrics.chromeHeight < 900)
    }

    @Test func aTinyScreenStillShowsAFewRows() {
        #expect(PanelMetrics.maxListHeight(visibleScreenHeight: 300) == PanelMetrics.minimumListHeight)
        #expect(PanelMetrics.maxListHeight(visibleScreenHeight: -5) == PanelMetrics.minimumListHeight)
        #expect(PanelMetrics.maxListHeight(visibleScreenHeight: .nan) == PanelMetrics.minimumListHeight)
    }

    @Test func eightAppsFitOnTheSmallestMacBookWithoutScrolling() {
        // 13-inch MacBook Air at its default size: about 900 points under the menu bar.
        let eightRowsAndTwoCaptions: CGFloat = 8 * 37 + 2 * 25
        #expect(PanelMetrics.maxListHeight(visibleScreenHeight: 900) >= eightRowsAndTwoCaptions)
    }
}
