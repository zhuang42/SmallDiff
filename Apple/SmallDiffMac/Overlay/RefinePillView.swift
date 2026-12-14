import SwiftUI

struct RefinePillView: View {
    let onRefine: () -> Void
    var onVoiceEdit: (() -> Void)? = nil
    @State private var isHoveringRefine = false
    @State private var isHoveringMic = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onRefine) {
                HStack(spacing: 6) {
                    SmallDiffMarkView(size: 13)
                    Text("Refine")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.leading, 11)
                .padding(.trailing, onVoiceEdit == nil ? 11 : 9)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(isHoveringRefine ? 0.14 : 0.0))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHoveringRefine = hovering
                }
            }

            if let onVoiceEdit {
                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 14)

                Button(action: onVoiceEdit) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isHoveringMic ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(isHoveringMic ? 0.14 : 0.0))
                }
                .buttonStyle(.plain)
                .help("Voice Edit selection (⌥⇧V)")
                .accessibilityLabel("Voice Edit selection")
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.12)) {
                        isHoveringMic = hovering
                    }
                }
            }
        }
        .background(.regularMaterial, in: Capsule(style: .circular))
        .clipShape(Capsule(style: .circular))
        .overlay {
            Capsule(style: .circular)
                .strokeBorder(
                    (isHoveringRefine || isHoveringMic)
                        ? Color.accentColor.opacity(0.45)
                        : Color.primary.opacity(0.18),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity((isHoveringRefine || isHoveringMic) ? 0.22 : 0.14), radius: 7, x: 0, y: 2)
        .padding(8)
    }
}
