#if canImport(NaturalLanguage)
import Foundation
import NaturalLanguage

/// Shared on-device Apple `NaturalLanguage` helpers used by macOS, iOS, and `SmallDiffEval`:
/// - `NLTagger(.nameType)` extracts English + Chinese proper nouns (people, orgs, places) locally in ~1–2ms
///   without brittle hand-crafted regex or stopword dictionaries.
/// - `NLTokenizer(.word)` segments English + Chinese utterances cleanly for `PostDictationEditLearner`.
/// - `entitySpans(in:)` provides exact `Range<String.Index>` named-entity & unknown-OOV spans so
///   `PostDictationEditLearner` recovers full proper nouns (e.g. `"徐永昊"`, `"萨维申科"`) instead of chopped tails.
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

    /// Returns exact named-entity spans (`personalName`, `organizationName`, `placeName`),
    /// unknown-OOV spans (`.otherWord`, e.g. foreign transliterations like `"申科"` / `"特灵"`),
    /// and non-function-word content spans detected by Apple's on-device `NLTagger`.
    public static func entityAndOOVSpans(in text: String) -> (
        namedEntities: [Range<String.Index>],
        oovSpans: [Range<String.Index>],
        contentTokenSpans: [Range<String.Index>]
    ) {
        guard !text.isEmpty else { return ([], [], []) }

        var namedEntities: [Range<String.Index>] = []
        let nerTagger = NLTagger(tagSchemes: [.nameType])
        nerTagger.string = text
        let nerTags: Set<NLTag> = [.personalName, .organizationName, .placeName]
        nerTagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            if let tag, nerTags.contains(tag) {
                namedEntities.append(range)
            }
            return true
        }

        // Gather OOV (.otherWord) and non-function-word token spans via NLTagger(.nameTypeOrLexicalClass)
        // so unknown transliterations stop cleanly at verbs, particles, conjunctions, and common nouns.
        var oovSpans: [Range<String.Index>] = []
        var contentTokenSpans: [Range<String.Index>] = []
        let posTagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
        posTagger.string = text
        let stopTags: Set<NLTag> = [
            .verb, .preposition, .conjunction, .particle, .pronoun,
            .adverb, .determiner, .interjection, .classifier, .number
        ]
        posTagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameTypeOrLexicalClass,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            guard let tag else { return true }
            if tag == .otherWord || nerTags.contains(tag) {
                oovSpans.append(range)
            }
            if !stopTags.contains(tag) {
                contentTokenSpans.append(range)
            }
            return true
        }

        return (namedEntities, oovSpans, contentTokenSpans)
    }

    /// Compact `NLTagger` diagnostic string for eval traces (never used in scoring).
    public static func debugTagSummary(in text: String) -> String {
        guard !text.isEmpty else { return "" }
        let tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
        tagger.string = text
        var parts: [String] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameTypeOrLexicalClass,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            let token = String(text[range])
            let tagName = tag?.rawValue ?? "nil"
            parts.append("\(token):\(tagName)")
            return true
        }
        return parts.joined(separator: " ")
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
