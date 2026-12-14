import SwiftUI

/// Lightweight peripheral suggestion chip shown on macOS after a natural sentence pause
/// when on-device Proactive mode finds a meaningful improvement.
/// - Vanishes instantly when the user keeps typing (zero keystroke hijack).
/// - Clicking opens the unified 392pt PreviewPopoverView with 0ms latency.
/// - Clicking `×` dismisses and records a one-way hash so the same sentence is never re-suggested.
struct ProactiveChipView: View {
    let previewText: String
    let onInspect: () -> Void
    let onDismiss: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onInspect) {
                HStack(spacing: 6) {
                    SmallDiffMarkView(size: 13)
                    Text(previewText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 230, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click or press ⌥⇧R to preview and replace")

            Divider()
                .frame(height: 12)
                .opacity(0.45)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Ignore suggestion")
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(.regularMaterial)
                .overlay(
                    Capsule()
                        .fill(Color.accentColor.opacity(isHovering ? 0.14 : 0.05))
                )
        )
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    isHovering ? Color.accentColor.opacity(0.55) : Color.accentColor.opacity(0.28),
                    lineWidth: 0.9
                )
        )
        .compositingGroup()
        .shadow(color: .black.opacity(isHovering ? 0.24 : 0.16), radius: 8, x: 0, y: 3)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .padding(8)
    }
}
