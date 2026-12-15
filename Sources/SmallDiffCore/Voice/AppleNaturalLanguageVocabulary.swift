#if canImport(NaturalLanguage)
import Foundation
import NaturalLanguage

/// Shared on-device Apple `NaturalLanguage` helpers used by macOS, iOS, and `SmallDiffEval`:
/// - `NLTagger(.nameType)` extracts English + Chinese proper nouns (people, orgs, places) locally in ~1–2ms
///   without brittle hand-crafted regex or stopword dictionaries.
/// - `NLTokenizer(.word)` segments English + Chinese utterances cleanly for `PostDictationEditLearner`.
public enum AppleNaturalLanguageVocabulary {
    /// Extracts privacy-scrubbed proper nouns + code identifiers from raw text in RAM.
    /// The caller discards the raw text immediately after this call returns.
    public static func extractTerms(from rawText: String, limit: Int = 120) -> [String] {
        guard !rawText.isEmpty, limit > 0 else { return [] }
        let bounded = rawText.count > 6_000 ? String(rawText.prefix(6_000)) : rawText
        let entities = extractNamedEntities(from: bounded, limit: min(limit, 80))
        return ContextTermExtractor.extractTerms(
            from: bounded,
            additionalProperNouns: entities,
            limit: limit
        )
    }

    /// Runs Apple's built-in on-device NER (`NLTagger(.nameType)`) to identify people, organizations,
    /// and places across English and Chinese (e.g. "Antigravity", "蓝舟", "Kubernetes", "Vancouver").
    public static func extractNamedEntities(from text: String, limit: Int = 80) -> [String] {
        guard !text.isEmpty, limit > 0 else { return [] }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        let acceptedTags: Set<NLTag> = [.personalName, .organizationName, .placeName]

        var results: [String] = []
        var seen = Set<String>()

        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: options
        ) { tag, tokenRange in
            guard let tag, acceptedTags.contains(tag) else { return true }
            let candidate = String(text[tokenRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContextTermExtractor.isSafeVocabularyTerm(candidate) else { return true }
            if seen.insert(candidate.lowercased()).inserted {
                results.append(candidate)
                if results.count >= limit { return false }
            }
            return true
        }
        return results
    }

    /// Language-aware word segmentation via Apple's native `NLTokenizer(unit: .word)` (EN + ZH).
    public static func tokenizeWords(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                tokens.append(token)
            }
            return true
        }
        return tokens
    }
}
#endif
