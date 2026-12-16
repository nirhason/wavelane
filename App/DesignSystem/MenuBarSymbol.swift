import AppKit

/// The menu-bar icon: a wave running between two lanes. The wave grows with
/// the output volume and lies flat, under a slash, when muted. A dot on its
/// top right corner: an update waits.
enum MenuBarSymbol {
    static let size = NSSize(width: 22, height: 18)

    /// The wave's height as a fraction of its full height.
    static func amplitude(level: Float, muted: Bool) -> Double {
        if muted { return 0 }
        let clamped = level.isFinite ? min(1, max(0, level)) : 0
        return 0.35 + 0.65 * Double(clamped)
    }

    @MainActor
    static func image(level: Float, muted: Bool, dot: Bool = false) -> NSImage {
        let amplitude = amplitude(level: level, muted: muted)
        let image = NSImage(size: size, flipped: false) { bounds in
            draw(in: bounds, amplitude: amplitude, muted: muted, dot: dot)
            return true
        }
        // Takes the menu bar's own colour, light or dark.
        image.isTemplate = true
        image.accessibilityDescription = "Output volume"
        return image
    }

    private static func draw(in bounds: NSRect, amplitude: Double, muted: Bool, dot: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let whole = muted ? 0.85 : 1.0
        let center = CGPoint(x: bounds.midX, y: bounds.midY)

        // The two lanes.
        NSColor.black.withAlphaComponent(0.55 * whole).setFill()
        for offset in [-6.0, 6.0] {
            let lane = NSRect(x: center.x - 8, y: center.y + offset - 0.8, width: 16, height: 1.6)
            NSBezierPath(roundedRect: lane, xRadius: 0.8, yRadius: 0.8).fill()
        }

        // The wave between them: one and a half cycles.
        let wave = NSBezierPath()
        let width = 15.0, halfHeight = 3.3, steps = 30
        for step in 0...steps {
            let t = Double(step) / Double(steps)
            let point = CGPoint(
                x: center.x - width / 2 + width * t,
                y: center.y + sin(t * 1.5 * 2 * .pi) * amplitude * halfHeight
            )
            step == 0 ? wave.move(to: point) : wave.line(to: point)
        }
        wave.lineWidth = 1.9
        wave.lineCapStyle = .round
        wave.lineJoinStyle = .round
        NSColor.black.withAlphaComponent(whole).setStroke()
        wave.stroke()

        if muted {
            let slash = NSBezierPath()
            slash.move(to: CGPoint(x: bounds.minX + 4, y: bounds.maxY - 2))
            slash.line(to: CGPoint(x: bounds.maxX - 4, y: bounds.minY + 2))
            slash.lineCapStyle = .round
            // A gap cut around the slash, so that it reads at this size.
            context.saveGState()
            context.setBlendMode(.destinationOut)
            slash.lineWidth = 4.2
            NSColor.black.setStroke()
            slash.stroke()
            context.restoreGState()
            slash.lineWidth = 1.6
            NSColor.black.withAlphaComponent(whole).setStroke()
            slash.stroke()
        }

        if dot {
            let place = NSRect(x: bounds.maxX - 6.5, y: bounds.maxY - 6.5, width: 6, height: 6)
            context.saveGState()
            context.setBlendMode(.destinationOut)
            NSBezierPath(ovalIn: place.insetBy(dx: -1.5, dy: -1.5)).fill()
            context.restoreGState()
            NSColor.black.setFill()
            NSBezierPath(ovalIn: place).fill()
        }
    }
}
