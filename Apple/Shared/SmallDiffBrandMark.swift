import SwiftUI

/// Crisp geometric SmallDiff emblem matching the App Icon:
/// three typographic lines with a highlighted middle diff segment and precision 4-point spark.
struct SmallDiffMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        let barH = max(1.4, h * 0.13)
        let r = barH / 2

        // Top full line
        path.addRoundedRect(
            in: CGRect(x: w * 0.10, y: h * 0.18, width: w * 0.68, height: barH),
            cornerSize: CGSize(width: r, height: r)
        )

        // Middle line: left stub + emphasized diff pill
        path.addRoundedRect(
            in: CGRect(x: w * 0.10, y: h * 0.44, width: w * 0.18, height: barH),
            cornerSize: CGSize(width: r, height: r)
        )
        path.addRoundedRect(
            in: CGRect(x: w * 0.34, y: h * 0.425, width: w * 0.34, height: barH * 1.25),
            cornerSize: CGSize(width: r * 1.25, height: r * 1.25)
        )

        // Bottom line
        path.addRoundedRect(
            in: CGRect(x: w * 0.10, y: h * 0.70, width: w * 0.54, height: barH),
            cornerSize: CGSize(width: r, height: r)
        )

        // Precision 4-point sparkle diamond at top-right of the diff pill
        let cx = w * 0.83
        let cy = h * 0.34
        let outer = min(w, h) * 0.165
        let inner = outer * 0.30
        path.move(to: CGPoint(x: cx, y: cy - outer))
        path.addQuadCurve(to: CGPoint(x: cx + outer, y: cy), control: CGPoint(x: cx + inner, y: cy - inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + outer), control: CGPoint(x: cx + inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx - outer, y: cy), control: CGPoint(x: cx - inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - outer), control: CGPoint(x: cx - inner, y: cy - inner))
        path.closeSubpath()

        return path
    }
}

/// Accent-colored inline SmallDiff mark for pills, headers, and keyboard bars.
struct SmallDiffMarkView: View {
    var size: CGFloat = 15
    var monochrome: Bool = false

    var body: some View {
        ZStack {
            if monochrome {
                SmallDiffMarkShape()
                    .fill(.primary)
            } else {
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let barH = max(1.5, h * 0.14)

                    // Neutral lines
                    RoundedRectangle(cornerRadius: barH / 2)
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: w * 0.66, height: barH)
                        .position(x: w * 0.10 + w * 0.33, y: h * 0.24)

                    RoundedRectangle(cornerRadius: barH / 2)
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: w * 0.18, height: barH)
                        .position(x: w * 0.10 + w * 0.09, y: h * 0.50)

                    // Highlighted emerald diff segment
                    RoundedRectangle(cornerRadius: barH * 0.65)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.15, green: 0.84, blue: 0.60), Color(red: 0.09, green: 0.70, blue: 0.54)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: w * 0.35, height: barH * 1.3)
                        .position(x: w * 0.34 + w * 0.175, y: h * 0.50)

                    RoundedRectangle(cornerRadius: barH / 2)
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: w * 0.52, height: barH)
                        .position(x: w * 0.10 + w * 0.26, y: h * 0.76)

                    // Precision 4-point spark
                    SparkDiamondShape()
                        .fill(Color(red: 0.20, green: 0.88, blue: 0.65))
                        .frame(width: w * 0.30, height: h * 0.30)
                        .position(x: w * 0.83, y: h * 0.35)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct SparkDiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width / 2
        let ry = rect.height / 2
        let ix = rx * 0.28
        let iy = ry * 0.28
        p.move(to: CGPoint(x: cx, y: cy - ry))
        p.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + ix, y: cy - iy))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + ix, y: cy + iy))
        p.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - ix, y: cy + iy))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - ix, y: cy - iy))
        p.closeSubpath()
        return p
    }
}
