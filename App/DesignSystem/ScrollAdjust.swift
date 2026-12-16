import AppKit

/// Decides whom a turn of the wheel, or two fingers on a trackpad, belongs
/// to: the slider under the pointer or the list the slider stands in. One
/// gesture has one owner to its end, so that a list being scrolled does not
/// stop, and no volume changes, because a slider passed under the pointer.
struct ScrollOwner {
    enum Owner: Equatable {
        case list
        case slider(ObjectIdentifier)
    }

    /// Turns of a plain wheel closer together than this are one gesture: a
    /// wheel does not say when it starts and stops.
    static let wheelPause: TimeInterval = 0.3

    private var owner: Owner = .list
    private var lastTurn: TimeInterval = -.infinity

    /// `hovered` is the slider under the pointer now.
    mutating func owner(
        phase: NSEvent.Phase, momentum: NSEvent.Phase, time: TimeInterval, hovered: ObjectIdentifier?
    ) -> Owner {
        defer { lastTurn = time }
        let under: Owner = hovered.map(Owner.slider) ?? .list
        if !momentum.isEmpty { return owner }
        if phase.isEmpty {
            // A slider that the pointer has left is left; a list goes on.
            let goesOn = time - lastTurn < Self.wheelPause && (owner == .list || owner == under)
            if !goesOn { owner = under }
        } else if phase.contains(.began) || phase.contains(.mayBegin) {
            owner = under
        }
        return owner
    }
}

enum ScrollTravel {
    /// How far two fingers go for the whole length of a slider, in points.
    static let fullLength = 320.0
    /// One notch of a wheel.
    static let notch = 0.02

    /// How much of the slider's length this much scrolling is. Fingers or
    /// wheel up, or to the right, is always louder, whichever way the user
    /// has the content of windows move.
    static func amount(deltaX: Double, deltaY: Double, isPrecise: Bool, isInverted: Bool) -> Double {
        let up = isInverted ? -deltaY : deltaY
        let right = isInverted ? deltaX : -deltaX
        let delta = abs(up) >= abs(right) ? up : right
        guard delta != 0 else { return 0 }
        if isPrecise { return delta / fullLength }
        // A fast wheel reports many lines at once: never a leap.
        return min(3, max(1, abs(delta))) * notch * (delta < 0 ? -1 : 1)
    }

    /// Where the slider is after it. `detent` is a place that one gesture
    /// does not go past, the 100% of a slider that goes on into boost.
    static func position(from start: Double, adding amount: Double, to now: Double, detent: Double?) -> Double {
        var next = min(1, max(0, now + amount))
        if let detent {
            let slack = 0.0001
            if start < detent - slack { next = min(next, detent) }
            if start > detent + slack { next = max(next, detent) }
        }
        return next
    }
}

/// Hands scrolling over a slider to that slider. SwiftUI has no such event on
/// the Mac; one listener serves them all, and only while the pointer is on one.
@MainActor
final class ScrollAdjust {
    static let shared = ScrollAdjust()

    private var hovered: (id: ObjectIdentifier, scroll: (Double) -> Void)?
    private var owner = ScrollOwner()
    private var monitor: Any?

    func entered(_ id: ObjectIdentifier, scroll: @escaping (Double) -> Void) {
        hovered = (id, scroll)
        // Stays from here on, so that a gesture that began on the list and
        // one that began on a slider are told apart.
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let isTaken = MainActor.assumeIsolated { ScrollAdjust.shared.takes(event) }
            return isTaken ? nil : event
        }
    }

    func left(_ id: ObjectIdentifier) {
        if hovered?.id == id { hovered = nil }
    }

    private func takes(_ event: NSEvent) -> Bool {
        let owner = owner.owner(
            phase: event.phase, momentum: event.momentumPhase, time: event.timestamp, hovered: hovered?.id
        )
        guard case let .slider(id) = owner else { return false }
        // What a flick leaves behind would go on turning the volume up after
        // the hand has stopped.
        guard event.momentumPhase.isEmpty, let hovered, hovered.id == id else { return true }
        let amount = ScrollTravel.amount(
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
            isPrecise: event.hasPreciseScrollingDeltas, isInverted: event.isDirectionInvertedFromDevice
        )
        if amount != 0 { hovered.scroll(amount) }
        return true
    }
}

/// One stretch of scrolling on one slider: begins with the first turn and is
/// over when there has been none for a moment.
@MainActor
final class ScrollSession {
    static let pause: Duration = .milliseconds(300)

    private var start = 0.0
    private(set) var position: Double?
    private var ending: Task<Void, Never>?

    /// Returns where the slider is to be.
    func scroll(
        _ amount: Double, from current: Double, detent: Double?,
        onBegin: () -> Void, onEnd: @escaping @MainActor () -> Void
    ) -> Double {
        if position == nil {
            start = current
            onBegin()
        }
        let next = ScrollTravel.position(from: start, adding: amount, to: position ?? current, detent: detent)
        position = next
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            self?.position = nil
            onEnd()
        }
        return next
    }
}
