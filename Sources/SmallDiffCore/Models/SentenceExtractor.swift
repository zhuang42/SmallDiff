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
/// Avoids splitting inside decimals (`3.14`), version numbers (`v0.2`), URLs, or common abbreviations (`e.g.`),
/// while preserving indented lines, closing quotes/parentheses, and multi-character end punctuation (`?!`, `!!!`).
public enum SentenceExtractor {
    public static func extractSentence(in fullText: String, caretUTF16Offset: Int) -> ExtractedSentence? {
        let ns = fullText as NSString
        let total = ns.length
        guard total > 0 else { return nil }

        let clampedCaret = max(0, min(caretUTF16Offset, total))

        // Determine the current line bounds so we never jump across newlines onto another paragraph.
        var lineStart = clampedCaret
        while lineStart > 0 && !isNewlineUTF16(ns.character(at: lineStart - 1)) {
            lineStart -= 1
        }
        var lineEnd = clampedCaret
        while lineEnd < total && !isNewlineUTF16(ns.character(at: lineEnd)) {
            lineEnd += 1
        }
        guard lineStart < lineEnd else { return nil }

        // Resolve an anchor inside [lineStart, lineEnd - 1] on the current line.
        var anchor = min(clampedCaret, lineEnd - 1)

        // If the caret sits inside leading indentation spaces on a non-empty line, step forward to the first content char.
        if isHorizontalWhitespaceUTF16(ns.character(at: anchor)) {
            var back = anchor
            while back > lineStart && isHorizontalWhitespaceUTF16(ns.character(at: back)) {
                back -= 1
            }
            if !isHorizontalWhitespaceUTF16(ns.character(at: back)) {
                anchor = back
            } else {
                var forward = anchor
                while forward < lineEnd && isHorizontalWhitespaceUTF16(ns.character(at: forward)) {
                    forward += 1
                }
                guard forward < lineEnd else { return nil }
                anchor = forward
            }
        }

        // If caret sits on closing quotes/parens or end punctuation (e.g. `."` or `?!`), step back into the sentence body.
        while anchor > lineStart && isClosingWrapperUTF16(ns.character(at: anchor)) {
            anchor -= 1
        }
        while anchor > lineStart && isSentenceEndUTF16(ns.character(at: anchor)) && !isDecimalOrIdentifierDot(in: ns, at: anchor) {
            anchor -= 1
        }

        // Walk backward to sentence start on this line.
        var start = anchor
        while start > lineStart {
            let prevIndex = start - 1
            let ch = ns.character(at: prevIndex)
            if isSentenceEndUTF16(ch) && !isDecimalOrIdentifierDot(in: ns, at: prevIndex) {
                break
            }
            if isClosingWrapperUTF16(ch) && prevIndex > lineStart {
                let beforeWrapper = ns.character(at: prevIndex - 1)
                if isSentenceEndUTF16(beforeWrapper) && !isDecimalOrIdentifierDot(in: ns, at: prevIndex - 1) {
                    break
                }
            }
            start = prevIndex
        }

        // Walk forward to sentence end (including consecutive `?!`/`!!!` and trailing closing quotes/parens).
        var end = anchor
        while end < lineEnd {
            let ch = ns.character(at: end)
            if isSentenceEndUTF16(ch) && !isDecimalOrIdentifierDot(in: ns, at: end) {
                end += 1
                while end < lineEnd && isSentenceEndUTF16(ns.character(at: end)) && !isDecimalOrIdentifierDot(in: ns, at: end) {
                    end += 1
                }
                while end < lineEnd && isClosingWrapperUTF16(ns.character(at: end)) {
                    end += 1
                }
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

    private static func isClosingWrapperUTF16(_ unit: unichar) -> Bool {
        // ", ', ), ], ”, ’
        unit == 0x22 || unit == 0x27 || unit == 0x29 || unit == 0x5D || unit == 0x201D || unit == 0x2019
    }

    private static func isIdentifierCharUTF16(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || unit == 0x5F || unit == 0x2F // _ or /
    }

    /// Keeps dots inside `3.14`, `v0.1.2`, `api.example.com`, `Info.plist`, or `e.g.` intact,
    /// without treating sentence-ending `."` or `.)` as interior dots.
    private static func isDecimalOrIdentifierDot(in ns: NSString, at index: Int) -> Bool {
        guard ns.character(at: index) == 0x2E else { return false } // '.'
        let total = ns.length
        let hasPrevIdent = (index > 0) && isIdentifierCharUTF16(ns.character(at: index - 1))
        let hasNextIdent = (index + 1 < total) && isIdentifierCharUTF16(ns.character(at: index + 1))
        if hasPrevIdent && hasNextIdent {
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
