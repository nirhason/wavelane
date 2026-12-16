import SwiftUI

struct SliderInteraction: Equatable {
    var dragging = false
    var hovering = false
    /// The arrow keys move it, and the keyboard is in use.
    var focused = false
}

/// Everything a slider does except how it looks: dragging, arrow keys, focus
/// and VoiceOver. The content closure draws it. `position` is 0…1.
struct TrackSlider<Content: View>: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    /// How far inside the ends the travel stops (a thumb's radius).
    var inset: CGFloat = 0
    var step = 0.02
    /// Where a double-click puts the slider; nil where it does nothing.
    var resetPosition: Double?
    /// A place that one stretch of scrolling does not go past.
    var scrollDetent: Double?
    /// True when a change begins, false when it is over (the mouse was let
    /// go, or a key press has been applied).
    var onEditingChanged: (Bool) -> Void = { _ in }
    @ViewBuilder var content: (SliderInteraction, CGSize) -> Content

    @State private var dragging = false
    @State private var hovering = false
    @State private var presses = DoublePress()
    /// From the second press of a double-click until it is let go: the
    /// slider is where it was reset to, not under the pointer.
    @State private var wasReset = false
    @State private var scrolling = ScrollSession()
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geometry in
            content(SliderInteraction(dragging: dragging, hovering: hovering && isEnabled, focused: focused && KeyboardUse.shared.isActive), geometry.size)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(.rect)
                .gesture(drag(in: geometry.size), isEnabled: isEnabled)
        }
        .onHover { inside in
            hovering = inside
            if inside { listenToScrolling() } else { ScrollAdjust.shared.left(ObjectIdentifier(scrolling)) }
        }
        .onDisappear { ScrollAdjust.shared.left(ObjectIdentifier(scrolling)) }
        .focusable(isEnabled)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .downArrow], phases: [.down, .repeat]) { _ in
            nudge(-step)
            return .handled
        }
        .onKeyPress(keys: [.rightArrow, .upArrow], phases: [.down, .repeat]) { _ in
            nudge(step)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudge(step * 2.5)
            case .decrement: nudge(-step * 2.5)
            @unknown default: break
            }
        }
    }

    private func listenToScrolling() {
        ScrollAdjust.shared.entered(ObjectIdentifier(scrolling)) { amount in
            guard isEnabled, !dragging else { return }
            position = scrolling.scroll(
                amount, from: position, detent: scrollDetent,
                onBegin: { onEditingChanged(true) }, onEnd: { onEditingChanged(false) }
            )
        }
    }

    private func nudge(_ amount: Double) {
        guard isEnabled else { return }
        onEditingChanged(true)
        position = min(1, max(0, position + amount))
        onEditingChanged(false)
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                let length = size.width - inset * 2
                guard length > 0, !wasReset else { return }
                if !dragging {
                    dragging = true
                    onEditingChanged(true)
                    if presses.began(at: gesture.startLocation, time: gesture.time), let resetPosition {
                        wasReset = true
                        position = resetPosition
                        return
                    }
                }
                position = min(1, max(0, (gesture.location.x - inset) / length))
            }
            .onEnded { gesture in
                presses.ended(movedBy: hypot(gesture.translation.width, gesture.translation.height))
                wasReset = false
                guard dragging else { return }
                dragging = false
                onEditingChanged(false)
            }
    }
}

/// Reads a moving level inside its own body, so only this small view redraws
/// when the meters tick, not the row around it.
struct MeterReader<Content: View>: View {
    let meter: () -> MeterReading
    @ViewBuilder var content: (MeterReading) -> Content

    var body: some View { content(meter()) }
}

/// What is playing now: a hairline as long as the track above it, starting
/// where the track starts. Grey, yellow where it nears full scale, and red
/// there while a boost is being held back from clipping.
struct LevelMeter: View {
    let reading: MeterReading
    let length: CGFloat

    var body: some View {
        let loud = MeterBallistics.loudFrom
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.5))
                .frame(width: length * min(reading.position, loud))
            Rectangle()
                .fill(reading.limited ? Clear.clipping : Clear.loud)
                .frame(width: length * max(0, reading.position - loud))
        }
        .frame(height: 2.5)
        .clipShape(Capsule())
        .opacity(reading.position > 0.005 ? 1 : 0)
    }
}

/// A thin track with a round white thumb. The meter is a hairline just under
/// the track; the value appears above the thumb only while it is in use.
struct ClearSlider: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    /// Where boost begins along the track, for sliders that go past 100%.
    var boostFrom: Double?
    var muted = false
    var resetPosition: Double?
    var meter: () -> MeterReading = { .silent }
    var onEditingChanged: (Bool) -> Void = { _ in }

    private let thumb: CGFloat = 16

    #if DEBUG
    /// Development aid (`--show-values`): as if the pointer were on it.
    private static let alwaysShowsValue = CommandLine.arguments.contains("--show-values")
    #else
    private static let alwaysShowsValue = false
    #endif

    var body: some View {
        TrackSlider(
            label: label, valueText: valueText, position: $position, inset: thumb / 2,
            resetPosition: resetPosition, scrollDetent: boostFrom, onEditingChanged: onEditingChanged
        ) { interaction, size in
            let travel = max(0, size.width - thumb)
            let x = thumb / 2 + travel * position
            let unityX = boostFrom.map { thumb / 2 + travel * $0 } ?? size.width
            let accent = muted ? Color.secondary : Clear.accent
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.13))
                    .frame(height: 4)
                if boostFrom != nil {
                    // The stretch of the track that is boost, and a tick at 100%.
                    Capsule()
                        .fill(Clear.boost.opacity(0.28))
                        .frame(width: max(0, size.width - unityX), height: 4)
                        .offset(x: unityX)
                    Capsule()
                        .fill(Color.primary.opacity(0.35))
                        .frame(width: 1.5, height: 9)
                        .offset(x: unityX - 0.75)
                }
                Capsule()
                    .fill(accent)
                    .frame(width: min(x, unityX), height: 4)
                if x > unityX {
                    Rectangle()
                        .fill(muted ? Color.secondary : Clear.boost)
                        .frame(width: x - unityX, height: 4)
                        .offset(x: unityX)
                }
                MeterReader(meter: meter) { LevelMeter(reading: $0, length: size.width) }
                    .offset(y: 6.5)
                .accessibilityHidden(true)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .overlay(Circle().stroke(Clear.accent, lineWidth: interaction.focused ? 2.5 : 0).padding(-2.5))
                    .frame(width: thumb, height: thumb)
                    .scaleEffect(interaction.dragging ? 1.12 : 1)
                    .offset(x: x - thumb / 2)
            }
            .overlay(alignment: .topLeading) {
                if interaction.dragging || interaction.hovering || Self.alwaysShowsValue {
                    Text(valueText)
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        // Plain, never a material: one that comes and goes would
                        // change all of the glass with it. See `GlassSheet`.
                        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                        .fixedSize()
                        .alignmentGuide(.leading) { $0.width / 2 - x }
                        .offset(y: -17)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: 20)
    }
}

/// A slider shows the hand's own value from the moment it is touched until
/// the engine's answer has come back, so it never jumps to an older one.
struct HeldValue<Value: Equatable> {
    private(set) var value: Value?
    private(set) var editing = false

    mutating func begin() { editing = true }
    mutating func set(_ new: Value) { value = new }
    mutating func end() { editing = false }
    /// The engine reported a new value.
    mutating func engineChanged() { if !editing { value = nil } }
}
