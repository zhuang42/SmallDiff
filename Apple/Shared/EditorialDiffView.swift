import SwiftUI
import SmallDiffCore

/// Shared cross-platform preview & inline word-diff renderer for macOS and iOS.
/// Both Minimal and Native styles share ONE clean visual language:
/// - Default clean preview (`showDiff == false`): renders only the revised text cleanly,
///   since the user's original text remains visible right in the source editor.
/// - Word diff (`showDiff == true`): renders inline red-strikethrough deletions and green insertions.
struct EditorialDiffView: View {
    let revised: String
    let segments: [DiffSegment]
    let showDiff: Bool
    var fontSize: CGFloat = 13.5
    var compact: Bool = false

    init(
        outcome: RefineOutcome,
        showDiff: Bool,
        style: RefineStyle = .minimal,
        fontSize: CGFloat = 13.5,
        compact: Bool = false
    ) {
        _ = style
        if case .refined(_, let revised, let segments) = outcome {
            self.revised = revised
            self.segments = segments
        } else {
            self.revised = ""
            self.segments = []
        }
        self.showDiff = showDiff
        self.fontSize = fontSize
        self.compact = compact
    }

    var body: some View {
        Group {
            if showDiff {
                inlineWordDiff
            } else {
                cleanPreview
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
}
