import SwiftUI

struct RefinePillView: View {
    let onRefine: () -> Void

    var body: some View {
        Button(action: onRefine) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                Text("Refine")
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.16), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .padding(4)
    }
}
