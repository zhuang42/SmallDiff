import SwiftUI
import SmallDiffCore

public enum DiffAttributedText {
    public static func render(segments: [DiffSegment]) -> AttributedString {
        var combined = AttributedString()
        var previousOp: DiffOperation? = nil
        var previousText: String = ""

        for segment in segments {
            // Insert a clean unhighlighted separator when an insertion immediately follows a deletion
            // so `probally` and `probably` never visually collide.
            if previousOp == .delete && segment.operation == .insert {
                let prevIsPunct = previousText.trimmingCharacters(in: .punctuationCharacters).isEmpty
                let currIsPunct = segment.text.trimmingCharacters(in: .punctuationCharacters).isEmpty
                combined.append(AttributedString((prevIsPunct && currIsPunct) ? "\u{2009}" : " "))
            }

            var part = AttributedString(segment.text)
            switch segment.operation {
            case .equal:
                part.foregroundColor = .primary
            case .delete:
                part.foregroundColor = Color.red.opacity(0.92)
                part.backgroundColor = Color.red.opacity(0.14)
                part.strikethroughStyle = .single
            case .insert:
                part.foregroundColor = Color.green
                part.backgroundColor = Color.green.opacity(0.16)
            }
            combined.append(part)
            previousOp = segment.operation
            previousText = segment.text
        }
        return combined
    }

    /// Counts logical human edits: an adjacent delete+insert pair counts as 1 replacement edit
    /// instead of 2 separate segments.
    public static func logicalEditCount(segments: [DiffSegment]) -> Int {
        var count = 0
        var previousNonEqual: DiffOperation? = nil
        var sawAnyNonEqual = false

        for segment in segments {
            switch segment.operation {
            case .equal:
                previousNonEqual = nil
            case .delete:
                sawAnyNonEqual = true
                guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                count += 1
                previousNonEqual = .delete
            case .insert:
                sawAnyNonEqual = true
                guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                if previousNonEqual != .delete {
                    count += 1
                }
                previousNonEqual = .insert
            }
        }
        return (count == 0 && sawAnyNonEqual) ? 1 : count
    }
}
