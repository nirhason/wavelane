import SwiftUI

// What every direction shares: accessibility switches, the glass-or-solid
// surface, the boost scale, and the behaviour of a custom slider. The looks
// are each direction's own.

// MARK: - Accessibility switches

extension EnvironmentValues {
    /// The gallery's own switches, so Reduce Motion and Reduce Transparency
    /// can be judged without changing System Settings.
    @Entry var simulateReduceMotion = false
    @Entry var simulateReduceTransparency = false
}

/// True when the system's Reduce Motion is on, or the gallery simulates it.
@propertyWrapper
struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.simulateReduceMotion) private var simulated
    var wrappedValue: Bool { system || simulated }
}

/// True when the system's Reduce Transparency is on, or the gallery simulates it.
@propertyWrapper
struct ReducedTransparency: DynamicProperty {
    @Environment(\.accessibilityReduceTransparency) private var system
    @Environment(\.simulateReduceTransparency) private var simulated
    var wrappedValue: Bool { system || simulated }
}

// MARK: - Surfaces

private struct Surface<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    /// A colour laid over the solid fallback, standing in for the glass tint.
    let solidTint: Color?
    @ReducedTransparency private var opaque

    func body(content: Content) -> some View {
        if opaque {
            content
                .background {
                    ZStack {
                        shape.fill(Color(nsColor: .windowBackgroundColor))
                        if let solidTint { shape.fill(solidTint) }
                        shape.stroke(Color.primary.opacity(0.18), lineWidth: 1)
                    }
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
                }
        } else {
            content.glassEffect(glass, in: shape)
        }
    }
}

extension View {
    /// Liquid Glass, or a solid surface when transparency is reduced.
    func surface(_ glass: Glass = .regular, in shape: some Shape, solidTint: Color? = nil) -> some View {
        modifier(Surface(glass: glass, shape: shape, solidTint: solidTint))
    }
}

// MARK: - Theme

/// The few values a shared piece (the equalizer, the menus) takes from the
/// direction it appears in.
struct Theme {
    var accent: Color
    var boost: Color = .orange
    var design: Font.Design = .default
    var monospacedDigits = false

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: design)
    }
}

// MARK: - Boost scale

/// Where volume sits along a control that also carries boost: 0…100% takes
/// most of the travel, 100…400% the rest.
enum BoostScale {
    /// The fraction of the travel where 100% sits.
    static let unity = 0.7

    static func volume(at position: Double) -> Double {
        let p = min(1, max(0, position))
        // A little stickiness at 100%, so it is easy to come back to.
        if abs(p - unity) < 0.015 { return 1 }
        let value = p <= unity ? p / unity : 1 + 3 * (p - unity) / (1 - unity)
        return (value * 100).rounded() / 100
    }

    static func position(of volume: Double) -> Double {
        let v = min(4, max(0, volume))
        return v <= 1 ? v * unity : unity + (v - 1) / 3 * (1 - unity)
    }
}

extension SampleApp {
    /// The app's volume as a 0…1 position along a boost-capable control.
    var position: Binding<Double> {
        Binding(
            get: { BoostScale.position(of: self.volume) },
            set: { self.volume = BoostScale.volume(at: $0) }
        )
    }
}

// MARK: - Custom slider behaviour

struct SliderInteraction: Equatable {
    var dragging = false
    var hovering = false
    var focused = false
    var active: Bool { dragging || hovering || focused }
}

/// Everything a slider does except how it looks: dragging, arrow keys, focus
/// and VoiceOver. The content closure draws it.
struct CustomSlider<Content: View>: View {
    let label: String
    let valueText: String
    @Binding var position: Double
    var axis: Axis = .horizontal
    /// How far inside the ends the travel stops (a thumb's radius).
    var inset: CGFloat = 0
    /// Set for a control dragged by distance rather than by place (a dial):
    /// the points of drag that cover the whole range.
    var relativeTravel: CGFloat?
    var minimumDistance: CGFloat = 0
    var step = 0.02
    @ViewBuilder var content: (SliderInteraction, CGSize) -> Content

    @State private var dragging = false
    @State private var hovering = false
    @State private var dragStart: Double?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geometry in
            content(SliderInteraction(dragging: dragging, hovering: hovering, focused: focused), geometry.size)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(.rect)
                .gesture(drag(in: geometry.size))
        }
        .onHover { hovering = $0 }
        .focusable()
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

    private func nudge(_ amount: Double) {
        position = min(1, max(0, position + amount))
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { gesture in
                dragging = true
                if let relativeTravel {
                    let start = dragStart ?? position
                    dragStart = start
                    let moved = axis == .horizontal ? gesture.translation.width : -gesture.translation.height
                    position = min(1, max(0, start + moved / relativeTravel))
                } else {
                    let length = (axis == .horizontal ? size.width : size.height) - inset * 2
                    guard length > 0 else { return }
                    let along = axis == .horizontal ? gesture.location.x - inset : size.height - inset - gesture.location.y
                    position = min(1, max(0, along / length))
                }
            }
            .onEnded { _ in
                dragging = false
                dragStart = nil
            }
    }
}

// MARK: - Small shared pieces

struct AppIcon: View {
    let app: SampleApp
    var size: CGFloat = 22

    var body: some View {
        Image(nsImage: app.icon)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The speaker glyph for a level, plus muted.
func speakerSymbol(level: Double, muted: Bool) -> String {
    if muted { return "speaker.slash.fill" }
    switch level {
    case ...0: return "speaker.fill"
    case ..<0.34: return "speaker.wave.1.fill"
    case ..<0.67: return "speaker.wave.2.fill"
    default: return "speaker.wave.3.fill"
    }
}

func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

/// Animations that respect Reduce Motion: none at all when it is on.
extension View {
    func motion<V: Equatable>(_ animation: Animation, reduced: Bool, value: V) -> some View {
        self.animation(reduced ? nil : animation, value: value)
    }
}
