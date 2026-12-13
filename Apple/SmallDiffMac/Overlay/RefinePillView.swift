import SwiftUI

struct RefinePillView: View {
    let onRefine: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onRefine) {
            HStack(spacing: 6) {
                SmallDiffMarkView(size: 13)
                Text("Refine")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(.regularMaterial)
                    .overlay(
                        Capsule()
                            .fill(Color.accentColor.opacity(isHovering ? 0.14 : 0.0))
                    )
            )
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isHovering ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.16),
                        lineWidth: 0.85
                    )
            )
            .compositingGroup()
            .shadow(color: .black.opacity(isHovering ? 0.24 : 0.16), radius: 7, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .padding(8)
    }
}
