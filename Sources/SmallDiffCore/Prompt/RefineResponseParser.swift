import Foundation

public enum RefineResponseParser {
    private struct StructuredPayload: Decodable {
        let status: String
        let text: String?
    }

    /// Builds a validated `RefineOutcome` from structured fields (used by JSON parser and Apple FoundationModels `@Generable`).
    public static func buildOutcome(looksGood: Bool, revisedText: String, originalText: String) throws -> RefineOutcome {
        if looksGood {
            return .looksGood
        }
        let cleaned = stripEchoedInputTags(stripThinkingBlocks(revisedText))
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw RefineError.emptyResponse
        }
        let aligned = restoreOuterWhitespace(from: originalText, to: cleaned)
        if aligned == originalText {
            return .looksGood
        }
        let segments = WordDiffEngine.diff(original: originalText, revised: aligned)
        return .refined(original: originalText, revised: aligned, segments: segments)
    }

    public static func parse(rawContent: String, originalText: String) throws -> RefineOutcome {
        let withoutThinking = stripThinkingBlocks(rawContent)
        let stripped = stripMarkdownCodeFences(withoutThinking).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            throw RefineError.emptyResponse
        }

        if let payload = decodeStructuredPayload(from: stripped) {
            let normalizedStatus = payload.status
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            let rawText = payload.text ?? ""
            let cleaned = stripEchoedInputTags(rawText)
            let hasNonEmptyText = !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if normalizedStatus == "looks_good" || normalizedStatus == "looks good" || normalizedStatus == "unchanged" {
                if hasNonEmptyText {
                    let aligned = restoreOuterWhitespace(from: originalText, to: cleaned)
                    if aligned != originalText {
                        let segments = WordDiffEngine.diff(original: originalText, revised: aligned)
                        return .refined(original: originalText, revised: aligned, segments: segments)
                    }
                }
                return .looksGood
            }

            if normalizedStatus == "changed" || normalizedStatus == "refined" {
                if !hasNonEmptyText {
                    throw RefineError.emptyResponse
                }
                let aligned = restoreOuterWhitespace(from: originalText, to: cleaned)
                if aligned == originalText {
                    return .looksGood
                }
                let segments = WordDiffEngine.diff(original: originalText, revised: aligned)
                return .refined(original: originalText, revised: aligned, segments: segments)
            }
        }

        // Graceful fallback for OpenAI-compatible servers that ignore json_object response_format.
        let unescaped = stripEchoedInputTags(stripped)
        let trimmedFallback = unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedFallback.isEmpty {
            throw RefineError.emptyResponse
        }

        let lowerFallback = trimmedFallback.lowercased()
        let lowerOriginal = originalText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if (lowerFallback == "looks good" || lowerFallback == "looks good." || lowerFallback == "looks_good")
            && lowerOriginal != "looks good"
            && lowerOriginal != "looks good." {
            return .looksGood
        }

        let aligned = restoreOuterWhitespace(from: originalText, to: unescaped)
        if aligned == originalText {
            return .looksGood
        }
        let segments = WordDiffEngine.diff(original: originalText, revised: aligned)
        return .refined(original: originalText, revised: aligned, segments: segments)
    }

    private static func decodeStructuredPayload(from text: String) -> StructuredPayload? {
        let decoder = JSONDecoder()
        if let data = text.data(using: .utf8),
           let direct = try? decoder.decode(StructuredPayload.self, from: data) {
            return direct
        }
        // Attempt extraction of outermost JSON object if the model added surrounding whitespace or text.
        if let firstBrace = text.firstIndex(of: "{"),
           let lastBrace = text.lastIndex(of: "}"),
           firstBrace < lastBrace {
            let slice = String(text[firstBrace...lastBrace])
            if let data = slice.data(using: .utf8),
               let extracted = try? decoder.decode(StructuredPayload.self, from: data) {
                return extracted
            }
        }
        return nil
    }

    private static func stripThinkingBlocks(_ text: String) -> String {
        var result = text
        while let openRange = result.range(of: "<think>", options: .caseInsensitive),
              let closeRange = result.range(of: "</think>", options: .caseInsensitive, range: openRange.upperBound..<result.endIndex) {
            result.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        }
        return result
    }

    private static func stripMarkdownCodeFences(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return text }
        var lines = trimmed.components(separatedBy: "\n")
        if !lines.isEmpty && lines.first!.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if !lines.isEmpty && lines.last!.trimmingCharacters(in: .whitespaces) == "```" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private static func stripEchoedInputTags(_ text: String) -> String {
        var result = text
        if result.hasPrefix(RefinePromptBuilder.inputOpenTag) {
            result = String(result.dropFirst(RefinePromptBuilder.inputOpenTag.count))
            if result.hasPrefix("\n") {
                result.removeFirst()
            }
        }
        if result.hasSuffix(RefinePromptBuilder.inputCloseTag) {
            result = String(result.dropLast(RefinePromptBuilder.inputCloseTag.count))
            if result.hasSuffix("\n") {
                result.removeLast()
            }
        }
        return result
    }

    /// Preserves the exact outer leading/trailing whitespace & newlines of the original selection
    /// so in-place replacement never eats surrounding spaces or adds unintended trailing newlines.
    static func restoreOuterWhitespace(from original: String, to revised: String) -> String {
        let leadingOriginal = leadingWhitespace(of: original)
        let trailingOriginal = trailingWhitespace(of: original)

        let coreRevised = trimOuterWhitespace(of: revised)
        return leadingOriginal + coreRevised + trailingOriginal
    }

    private static func leadingWhitespace(of text: String) -> String {
        var idx = text.startIndex
        while idx < text.endIndex && text[idx].isWhitespace {
            idx = text.index(after: idx)
        }
        return String(text[text.startIndex..<idx])
    }

    private static func trailingWhitespace(of text: String) -> String {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            if text[prev].isWhitespace {
                idx = prev
            } else {
                break
            }
        }
        // Avoid duplicating whitespace if the entire string is whitespace.
        if idx == text.startIndex {
            return ""
        }
        return String(text[idx..<text.endIndex])
    }

    private static func trimOuterWhitespace(of text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
