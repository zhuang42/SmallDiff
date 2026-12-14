import SwiftUI
import SmallDiffCore

/// Shared cross-platform diff/preview renderer for macOS and iOS.
/// - Clean preview (`showDiff == false`): renders the revised text clearly without decoration.
/// - Inline word diff (`showDiff == true` & minor edit): renders red-strikethrough deletions and green insertions.
/// - Smart stacked comparison (`showDiff == true` & full-sentence rewrite): renders Original above
///   Suggested/Native English so heavy Chinglish->Native rewrites never dissolve into unreadable red/green confetti.
struct EditorialDiffView: View {
    let original: String
    let revised: String
    let segments: [DiffSegment]
    let isFullSentenceRewrite: Bool
    let showDiff: Bool
    let style: RefineStyle
    var fontSize: CGFloat = 13.5
    var compact: Bool = false

    init(
        outcome: RefineOutcome,
        showDiff: Bool,
        style: RefineStyle,
        fontSize: CGFloat = 13.5,
        compact: Bool = false
    ) {
        if case .refined(let original, let revised, let segments) = outcome {
            self.original = original
            self.revised = revised
            self.segments = segments
            self.isFullSentenceRewrite = outcome.isFullSentenceRewrite
        } else {
            self.original = ""
            self.revised = ""
            self.segments = []
            self.isFullSentenceRewrite = false
        }
        self.showDiff = showDiff
        self.style = style
        self.fontSize = fontSize
        self.compact = compact
    }

    var body: some View {
        Group {
            if !showDiff {
                cleanPreview
            } else if isFullSentenceRewrite {
                stackedRewriteComparison
            } else {
                inlineWordDiff
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cleanPreview: some View {
        Text(revised)
            .font(.system(size: fontSize))
            .lineSpacing(compact ? 1.5 : 2.5)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var inlineWordDiff: some View {
        Text(DiffAttributedText.render(segments: segments))
            .font(.system(size: fontSize))
            .lineSpacing(compact ? 1.5 : 2.5)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var stackedRewriteComparison: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                HStack(spacing: 4) {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: compact ? 9 : 10))
                        .foregroundStyle(Color.red.opacity(0.75))
                    Text("ORIGINAL")
                        .font(.system(size: compact ? 9 : 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(.secondary)
                }

                Text(original)
                    .font(.system(size: compact ? 12 : max(11.5, fontSize - 1)))
                    .lineSpacing(compact ? 1.0 : 1.5)
                    .foregroundStyle(.secondary)
                    .strikethrough(true, color: Color.red.opacity(0.60))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, compact ? 8 : 9)
            .padding(.vertical, compact ? 5 : 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.red.opacity(0.07),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.18), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: compact ? 9 : 10))
                        .foregroundStyle(Color.green)
                    Text(style == .native ? "NATIVE ENGLISH" : "SUGGESTED")
                        .font(.system(size: compact ? 9 : 10, weight: .semibold))
                        .tracking(0.5)
                        .foregroundStyle(Color.green)
                }

                Text(revised)
                    .font(.system(size: compact ? 13.5 : fontSize, weight: .medium))
                    .lineSpacing(compact ? 1.0 : 2.5)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, compact ? 8 : 9)
            .padding(.vertical, compact ? 5 : 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.green.opacity(0.09),
                in: RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: SmallDiffTokens.Radius.control, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.75)
            )
        }
    }
}
