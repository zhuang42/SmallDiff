import SwiftUI
import SmallDiffCore

public enum DiffAttributedText {
    public static func render(segments: [DiffSegment]) -> AttributedString {
        var combined = AttributedString()
        var previousOp: DiffOperation? = nil

        for segment in segments {
            // Add a subtle thin space when an insertion immediately follows a deletion so
            // `probally` and `probably` never visually collide (`probally probably`).
            if previousOp == .delete && segment.operation == .insert {
                combined.append(AttributedString("\u{2009}"))
            }

            var part = AttributedString(segment.text)
            switch segment.operation {
            case .equal:
                part.foregroundColor = .primary
            case .delete:
                part.foregroundColor = Color.red.opacity(0.92)
                part.backgroundColor = Color.red.opacity(0.13)
                part.strikethroughStyle = .single
            case .insert:
                part.foregroundColor = Color.green
                part.backgroundColor = Color.green.opacity(0.16)
            }
            combined.append(part)
            previousOp = segment.operation
        }
        return combined
    }
}
