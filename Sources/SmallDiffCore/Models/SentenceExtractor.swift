import Foundation

public struct ExtractedSentence: Equatable, Sendable {
    /// UTF-16 location and length matching `NSRange` / macOS `CFRange` indices.
    public let locationUTF16: Int
    public let lengthUTF16: Int
    public let text: String

    public init(locationUTF16: Int, lengthUTF16: Int, text: String) {
        self.locationUTF16 = locationUTF16
        self.lengthUTF16 = lengthUTF16
        self.text = text
    }
}

/// Extracts the active sentence around a UTF-16 cursor caret offset for no-selection `Option+Shift+R` refinement.
/// Avoids splitting inside decimals (`3.14`), version numbers (`v0.2`), URLs, or common abbreviations (`e.g.`).
public enum SentenceExtractor {
    public static func extractSentence(in fullText: String, caretUTF16Offset: Int) -> ExtractedSentence? {
        let ns = fullText as NSString
        let total = ns.length
        guard total > 0 else { return nil }

        let clampedCaret = max(0, min(caretUTF16Offset, total))

        // If caret sits just after trailing spaces or sentence punctuation at the end of a sentence,
        // step back into the sentence body so pressing Option+Shift+R right after typing "." grabs that sentence.
        // Never step back across a newline (a blank line should stay empty rather than grabbing the previous paragraph).
        var anchor = clampedCaret
        if anchor == total && anchor > 0 {
            anchor -= 1
        }
        if isNewlineUTF16(ns.character(at: anchor)) {
            if anchor > 0 && clampedCaret == anchor {
                // Caret sits right before a newline at the end of a non-empty line; step onto the last char of this line.
                let prev = anchor - 1
                if !isNewlineUTF16(ns.character(at: prev)) {
                    anchor = prev
                } else {
                    return nil
                }
            } else {
                return nil
            }
        }
        while anchor > 0 && isHorizontalWhitespaceUTF16(ns.character(at: anchor)) {
            anchor -= 1
        }
        if isNewlineUTF16(ns.character(at: anchor)) {
            return nil
        }
        if anchor > 0 && isSentenceEndUTF16(ns.character(at: anchor)) && !isDecimalOrIdentifierDot(in: ns, at: anchor) {
            let prev = anchor - 1
            if !isNewlineUTF16(ns.character(at: prev)) {
                anchor = prev
            }
        }

        // Walk backward to sentence start.
        var start = anchor
        while start > 0 {
            let prevIndex = start - 1
            let ch = ns.character(at: prevIndex)
            if isNewlineUTF16(ch) {
                break
            }
            if isSentenceEndUTF16(ch) && !isDecimalOrIdentifierDot(in: ns, at: prevIndex) {
                break
            }
            start = prevIndex
        }

        // Walk forward to sentence end (inclusive of closing punctuation).
        var end = anchor
        while end < total {
            let ch = ns.character(at: end)
            if isNewlineUTF16(ch) {
                break
            }
            if isSentenceEndUTF16(ch) && !isDecimalOrIdentifierDot(in: ns, at: end) {
                end += 1
                break
            }
            end += 1
        }

        // Trim outer whitespace so the selected range matches the clean sentence text.
        while start < end && isWhitespaceUTF16(ns.character(at: start)) {
            start += 1
        }
        while end > start && isWhitespaceUTF16(ns.character(at: end - 1)) {
            end -= 1
        }

        let length = end - start
        guard length > 0 else { return nil }
        let slice = ns.substring(with: NSRange(location: start, length: length))
        guard slice.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            return nil
        }
        return ExtractedSentence(locationUTF16: start, lengthUTF16: length, text: slice)
    }

    private static func isHorizontalWhitespaceUTF16(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09
    }

    private static func isWhitespaceUTF16(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }

    private static func isNewlineUTF16(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D
    }

    private static func isSentenceEndUTF16(_ unit: unichar) -> Bool {
        unit == 0x2E || unit == 0x3F || unit == 0x21 // . ? !
    }

    /// Keeps dots inside `3.14`, `v0.1.2`, `api.example.com`, `Info.plist`, or `e.g.` intact.
    private static func isDecimalOrIdentifierDot(in ns: NSString, at index: Int) -> Bool {
        guard ns.character(at: index) == 0x2E else { return false } // '.'
        let total = ns.length
        let hasNextNonSpace = (index + 1 < total) && !isWhitespaceUTF16(ns.character(at: index + 1))
        let hasPrevNonSpace = (index > 0) && !isWhitespaceUTF16(ns.character(at: index - 1))
        if hasPrevNonSpace && hasNextNonSpace {
            return true
        }
        // Handle trailing dot in `e.g.` or `i.e.`
        if index >= 3 {
            let snippet = ns.substring(with: NSRange(location: index - 3, length: 4)).lowercased()
            if snippet == "e.g." || snippet == "i.e." {
                return true
            }
        }
        return false
    }
}
