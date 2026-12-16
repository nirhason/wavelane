import AppKit
@testable import MenuBarApp
import Testing

@MainActor @Suite struct ScrollAdjustTests {
    private final class Slider {}
    private let one = Slider(), other = Slider()
    private var first: ObjectIdentifier { ObjectIdentifier(one) }
    private var second: ObjectIdentifier { ObjectIdentifier(other) }

    @Test func fingersThatStartOnTheListGoOnScrollingIt() {
        var owner = ScrollOwner()
        #expect(owner.owner(phase: .began, momentum: [], time: 0, hovered: nil) == .list)
        #expect(owner.owner(phase: .changed, momentum: [], time: 1, hovered: first) == .list)
        #expect(owner.owner(phase: [], momentum: .changed, time: 2, hovered: first) == .list)
        #expect(owner.owner(phase: .began, momentum: [], time: 3, hovered: first) == .slider(first))
        // The list moved under the pointer: still the slider's.
        #expect(owner.owner(phase: .changed, momentum: [], time: 4, hovered: second) == .slider(first))
        #expect(owner.owner(phase: [], momentum: .began, time: 5, hovered: nil) == .slider(first))
    }

    @Test func aWheelGoesOnWithTheListUntilItPauses() {
        var owner = ScrollOwner()
        #expect(owner.owner(phase: [], momentum: [], time: 0, hovered: nil) == .list)
        #expect(owner.owner(phase: [], momentum: [], time: 0.1, hovered: first) == .list)
        #expect(owner.owner(phase: [], momentum: [], time: 0.9, hovered: first) == .slider(first))
        // The pointer itself moved on to another slider.
        #expect(owner.owner(phase: [], momentum: [], time: 1, hovered: second) == .slider(second))
        #expect(owner.owner(phase: [], momentum: [], time: 1.1, hovered: nil) == .list)
    }

    @Test func upIsLouderWhicheverWayContentMoves() {
        #expect(ScrollTravel.amount(deltaX: 0, deltaY: 32, isPrecise: true, isInverted: false) == 0.1)
        #expect(ScrollTravel.amount(deltaX: 0, deltaY: -32, isPrecise: true, isInverted: true) == 0.1)
        #expect(ScrollTravel.amount(deltaX: 32, deltaY: 1, isPrecise: true, isInverted: true) == 0.1)
        #expect(ScrollTravel.amount(deltaX: 0, deltaY: 0, isPrecise: false, isInverted: true) == 0)
        // A wheel: a small turn is one notch, a fast one is never a leap.
        #expect(ScrollTravel.amount(deltaX: 0, deltaY: 0.1, isPrecise: false, isInverted: false) == ScrollTravel.notch)
        #expect(ScrollTravel.amount(deltaX: 0, deltaY: -40, isPrecise: false, isInverted: false) == -3 * ScrollTravel.notch)
    }

    /// Boost is chosen, never run into.
    @Test func oneStretchStopsAtTheDetent() {
        #expect(ScrollTravel.position(from: 0.5, adding: 0.4, to: 0.6, detent: 0.7) == 0.7)
        #expect(ScrollTravel.position(from: 0.7, adding: 0.1, to: 0.7, detent: 0.7) > 0.79)
        #expect(ScrollTravel.position(from: 0.9, adding: -0.5, to: 0.9, detent: 0.7) == 0.7)
        #expect(ScrollTravel.position(from: 0.5, adding: 0.9, to: 0.6, detent: nil) == 1)
        #expect(ScrollTravel.position(from: 0.5, adding: -0.9, to: 0.6, detent: nil) == 0)
    }

    @Test func aStretchBeginsOnceAddsUpAndEnds() async throws {
        let session = ScrollSession()
        var begun = 0, ended = 0
        func scroll(_ amount: Double) -> Double {
            // The slider's own place lags behind: the session keeps count.
            session.scroll(amount, from: 0.2, detent: nil, onBegin: { begun += 1 }, onEnd: { ended += 1 })
        }
        #expect(abs(scroll(0.1) - 0.3) < 1e-9)
        #expect(abs(scroll(0.1) - 0.4) < 1e-9)
        #expect(begun == 1 && ended == 0)
        for _ in 0..<40 where ended == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ended == 1)
        #expect(session.position == nil)
    }
}
