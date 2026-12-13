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
                part.foregroundColor = .red
                part.backgroundColor = Color.red.opacity(0.14)
                part.strikethroughStyle = .single
            case .insert:
                part.foregroundColor = .green
                part.backgroundColor = Color.green.opacity(0.16)
            }
            combined.append(part)
        }
        return combined
    }
}
