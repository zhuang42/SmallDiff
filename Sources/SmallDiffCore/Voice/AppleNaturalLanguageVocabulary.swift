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

    /// Returns exact named-entity spans (`personalName`, `organizationName`, `placeName`) via
    /// Apple's on-device `NLTagger(.nameType)` (supported for both English and Simplified Chinese),
    /// plus OOV/content POS spans ONLY when `NLTagger.availableTagSchemes` actually supports `.lexicalClass`
    /// for the dominant language (preventing spurious `.otherWord` tags on Chinese function words like `"跟"`).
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

        var oovSpans: [Range<String.Index>] = []
        var contentTokenSpans: [Range<String.Index>] = []
        let dominantLang = nerTagger.dominantLanguage ?? .undetermined
        let supportsLexicalPOS = dominantLang != .undetermined
            && NLTagger.availableTagSchemes(for: .word, language: dominantLang).contains(.lexicalClass)

        if supportsLexicalPOS {
            let posTagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
            posTagger.string = text
            let stopTags: Set<NLTag> = [
                .verb, .preposition, .conjunction, .particle, .pronoun,
                .adverb, .determiner, .interjection, .classifier, .number
            ]
            var tagged: [(NLTag, Range<String.Index>)] = []
            var sawFineGrainedPOS = false
            posTagger.enumerateTags(
                in: text.startIndex..<text.endIndex,
                unit: .word,
                scheme: .nameTypeOrLexicalClass,
                options: [.omitPunctuation, .omitWhitespace, .joinNames]
            ) { tag, range in
                guard let tag else { return true }
                tagged.append((tag, range))
                if tag != .otherWord && !nerTags.contains(tag) {
                    sawFineGrainedPOS = true
                }
                return true
            }
            // Only expose POS spans when the language actually has a lexical POS model (not dummy `.otherWord` everywhere).
            if sawFineGrainedPOS {
                for (tag, range) in tagged {
                    if tag == .otherWord || nerTags.contains(tag) {
                        oovSpans.append(range)
                    }
                    if !stopTags.contains(tag) {
                        contentTokenSpans.append(range)
                    }
                }
            }
        }

        return (namedEntities, oovSpans, contentTokenSpans)
    }

    /// Compact `NLTagger(.nameType)` + `NLTokenizer` diagnostic string for eval traces (never used in scoring).
    public static func debugTagSummary(in text: String) -> String {
        guard !text.isEmpty else { return "" }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        let lang = tagger.dominantLanguage?.rawValue ?? "und"
        let hasLex = tagger.dominantLanguage.map {
            NLTagger.availableTagSchemes(for: .word, language: $0).contains(.lexicalClass)
        } ?? false
        var nerParts: [String] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            if let tag, tag != .otherWord {
                nerParts.append("\(text[range]):\(tag.rawValue)")
            }
            return true
        }
        let toks = tokenizeWords(text).joined(separator: "|")
        return "lang=\(lang) lexPOS=\(hasLex) NER=[\(nerParts.joined(separator: ", "))] TOK=[\(toks)]"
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
