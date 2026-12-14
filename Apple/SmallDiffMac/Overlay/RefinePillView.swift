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
            .background {
                ZStack {
                    Capsule(style: .circular)
                        .fill(.regularMaterial)
                    Capsule(style: .circular)
                        .fill(Color.accentColor.opacity(isHovering ? 0.14 : 0.0))
                }
            }
            .overlay {
                Capsule(style: .circular)
                    .strokeBorder(
                        isHovering ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.18),
                        lineWidth: 1
                    )
            }
            .shadow(color: .black.opacity(isHovering ? 0.22 : 0.14), radius: 7, x: 0, y: 2)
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
