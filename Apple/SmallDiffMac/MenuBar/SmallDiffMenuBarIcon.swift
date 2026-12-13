import AppKit

/// Draws a razor-sharp, vector-rendered template `NSImage` for the macOS menu bar (`NSStatusItem`).
/// Mirrors SmallDiff's app icon silhouette (three typographic lines + highlighted diff segment + precision spark)
/// so the menu bar icon adapts natively to Light Mode, Dark Mode, and macOS 26 Liquid Glass wallpapers.
enum SmallDiffMenuBarIcon {
    enum VisualState {
        case ready
        case needsPermission
        case paused
    }

    static func makeImage(state: VisualState) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let h = rect.height
            let barH: CGFloat = 1.8
            let radius = barH / 2

            NSColor.labelColor.setFill()

            // Top line (AppKit y=0 is bottom)
            NSBezierPath(
                roundedRect: NSRect(x: 1.5, y: h - 4.8, width: 11.2, height: barH),
                xRadius: radius,
                yRadius: radius
            ).fill()

            // Middle line: left stub + emphasized diff pill
            NSBezierPath(
                roundedRect: NSRect(x: 1.5, y: h / 2 - barH / 2, width: 3.1, height: barH),
                xRadius: radius,
                yRadius: radius
            ).fill()

            NSBezierPath(
                roundedRect: NSRect(x: 5.8, y: h / 2 - 1.35, width: 6.4, height: 2.7),
                xRadius: 1.35,
                yRadius: 1.35
            ).fill()

            // Bottom line
            NSBezierPath(
                roundedRect: NSRect(x: 1.5, y: 3.0, width: 9.0, height: barH),
                xRadius: radius,
                yRadius: radius
            ).fill()

            // Precision 4-point sparkle at upper-right
            let spark = NSBezierPath()
            let cx: CGFloat = 14.8
            let cy: CGFloat = h - 6.0
            let outer: CGFloat = 2.6
            let inner: CGFloat = 0.72
            spark.move(to: NSPoint(x: cx, y: cy + outer))
            spark.curve(
                to: NSPoint(x: cx + outer, y: cy),
                controlPoint1: NSPoint(x: cx + inner, y: cy + inner),
                controlPoint2: NSPoint(x: cx + inner, y: cy + inner)
            )
            spark.curve(
                to: NSPoint(x: cx, y: cy - outer),
                controlPoint1: NSPoint(x: cx + inner, y: cy - inner),
                controlPoint2: NSPoint(x: cx + inner, y: cy - inner)
            )
            spark.curve(
                to: NSPoint(x: cx - outer, y: cy),
                controlPoint1: NSPoint(x: cx - inner, y: cy - inner),
                controlPoint2: NSPoint(x: cx - inner, y: cy - inner)
            )
            spark.curve(
                to: NSPoint(x: cx, y: cy + outer),
                controlPoint1: NSPoint(x: cx - inner, y: cy + inner),
                controlPoint2: NSPoint(x: cx - inner, y: cy + inner)
            )
            spark.close()
            spark.fill()

            // Subtle lower-right status ring when Accessibility permission still needs setup
            if state == .needsPermission {
                let badge = NSBezierPath(ovalIn: NSRect(x: 12.8, y: 2.2, width: 3.8, height: 3.8))
                badge.lineWidth = 1.25
                NSColor.labelColor.setStroke()
                badge.stroke()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}
