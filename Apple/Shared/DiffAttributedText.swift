import SwiftUI
import SmallDiffCore

public enum DiffAttributedText {
    public static func render(segments: [DiffSegment]) -> AttributedString {
        var combined = AttributedString()
        for segment in segments {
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
        }
        return combined
    }
}
