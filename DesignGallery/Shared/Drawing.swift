import SwiftUI

// Drawing helpers shared by the icons, the menu-bar symbols and the meters.

/// Reads a moving level inside its own body, so only this small view redraws
/// when the meters tick, not the row around it.
struct LevelReader<Content: View>: View {
    let level: () -> Double
    @ViewBuilder var content: (Double) -> Content

    var body: some View { content(level()) }
}

/// A sine wave across the rectangle's width, centred vertically.
struct WaveLine: Shape {
    var cycles = 2.0
    /// Peak height as a fraction of half the rectangle's height.
    var amplitude = 1.0
    var phase = 0.0

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(amplitude, phase) }
        set {
            amplitude = newValue.first
            phase = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let steps = max(24, Int(rect.width / 2))
        for step in 0...steps {
            let t = Double(step) / Double(steps)
            let x = rect.minX + rect.width * t
            let y = rect.midY - sin(t * cycles * 2 * .pi + phase) * amplitude * rect.height / 2
            if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

/// An app icon drawn on a 1024-point canvas and shown at any size, so the
/// 32-pixel version is the same drawing made small, as the system would do.
struct IconCanvas<Content: View>: View {
    let size: CGFloat
    @ViewBuilder var content: () -> Content

    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 1024 * 0.225, style: .continuous) }

    var body: some View {
        content()
            .frame(width: 1024, height: 1024)
            .clipShape(Self.shape)
            .scaleEffect(size / 1024)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The soft light along the top edge that makes an icon read as glass.
struct IconSheen: View {
    var strength = 0.35

    var body: some View {
        ZStack {
            IconCanvas<EmptyView>.shape
                .fill(LinearGradient(
                    colors: [.white.opacity(strength), .white.opacity(0)],
                    startPoint: .top, endPoint: .center
                ))
            IconCanvas<EmptyView>.shape
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.7), .white.opacity(0.08), .black.opacity(0.15)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 10
                )
        }
        .allowsHitTesting(false)
    }
}

/// A menu-bar symbol's frame: every direction draws into the same 22 × 18
/// box, in the current foreground colour, so it works as a template image.
struct SymbolCanvas<Content: View>: View {
    static var size: CGSize { CGSize(width: 22, height: 18) }
    var muted = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            content()
            if muted {
                // The slash, with a gap cut around it so it reads at this size.
                SlashShape()
                    .stroke(style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
                    .blendMode(.destinationOut)
                SlashShape()
                    .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .compositingGroup()
        .opacity(muted ? 0.85 : 1)
    }
}

private struct SlashShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 4, y: rect.minY + 2))
        path.addLine(to: CGPoint(x: rect.maxX - 4, y: rect.maxY - 2))
        return path
    }
}
