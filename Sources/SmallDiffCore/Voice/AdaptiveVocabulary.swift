import Foundation

/// Provenance of an automatically managed term inside SayKey's local vocabulary store.
public enum AdaptiveVocabSource: String, Codable, Equatable, Sendable {
    /// Term was explicitly corrected by the user after dictation or refinement (highest trust).
    case userCorrection
    /// Term was observed in the active window / document / clipboard context.
    case windowContext
}

/// Runtime context describing where the user is currently dictating, used to rank
/// a potentially large personal vocabulary (hundreds to 20,000+ terms) down to the
/// engine's exact biasing budget (1,000 for Google Gemini Live 1, 100 for Apple Speech).
public struct VocabularyContext: Equatable, Sendable {
    public let appBundleID: String?
    public let topicKeys: [String]
    public let liveTerms: [String]

    public init(
        appBundleID: String? = nil,
        topicKeys: [String] = [],
        liveTerms: [String] = []
    ) {
        let trimmedApp = appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.appBundleID = (trimmedApp?.isEmpty == false) ? trimmedApp : nil
        self.topicKeys = Self.normalizeKeys(topicKeys, limit: 12)
        self.liveTerms = liveTerms
    }

    public static func normalizeKeys(_ rawKeys: [String], limit: Int = 12) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawKeys {
            let key = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard key.count >= 2, key.count <= 48 else { continue }
            if seen.insert(key).inserted {
                result.append(key)
                if result.count >= limit { break }
            }
        }
        return result
    }
}

/// Compact local vocabulary entry persisted on-device.
/// Stores ONLY the sanitized short term and lightweight context/frecency metadata —
/// never raw prose, sentences, screenshots, or audio.
public struct AdaptiveVocabEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: String { term.lowercased() }

    public var term: String
    public var source: AdaptiveVocabSource
    public var hits: Int
    public var lastSeenAt: Date
    /// Lightweight per-app affinity counts (capped at top 8 bundle IDs per term).
    public var appHits: [String: Int]
    /// Lightweight workspace / document / window topic affinity counts (capped at top 8 keys per term).
    public var topicHits: [String: Int]

    public init(
        term: String,
        source: AdaptiveVocabSource,
        hits: Int = 1,
        lastSeenAt: Date = Date(),
        appHits: [String: Int] = [:],
        topicHits: [String: Int] = [:]
    ) {
        self.term = term
        self.source = source
        self.hits = max(1, hits)
        self.lastSeenAt = lastSeenAt
        self.appHits = appHits
        self.topicHits = topicHits
    }

    private enum CodingKeys: String, CodingKey {
        case term
        case source
        case hits
        case lastSeenAt
        case appHits
        case topicHits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.term = try container.decode(String.self, forKey: .term)
        self.source = try container.decode(AdaptiveVocabSource.self, forKey: .source)
        self.hits = max(1, try container.decodeIfPresent(Int.self, forKey: .hits) ?? 1)
        self.lastSeenAt = try container.decodeIfPresent(Date.self, forKey: .lastSeenAt) ?? Date()
        self.appHits = try container.decodeIfPresent([String: Int].self, forKey: .appHits) ?? [:]
        self.topicHits = try container.decodeIfPresent([String: Int].self, forKey: .topicHits) ?? [:]
    }
}

/// SayKey's self-managed local vocabulary store shared across Google Gemini Live 1 (up to 1,000 slots)
/// and Apple On-Device Speech (up to 100 slots).
///
/// Ranking design (scales smoothly from 10 to 20,000+ entries in ~1-2ms with zero fragile heuristics):
/// 1. Live window terms currently visible on screen get immediate priority.
/// 2. Stored terms are ranked by a single transparent contextual-frecency score:
///    - Explicit user correction priority (ASR provably needed help here)
///    - Current app (`bundleID`) & workspace/topic affinity (WeChat terms stay in WeChat; Xcode terms in Xcode)
///    - Live-screen overlap boost
///    - Smooth frequency × recency half-life decay
/// 3. Ephemeral single-hit window terms older than 14 days prune automatically; strict safety filter
///    rejects URLs, emails, secrets, UUIDs, pure numbers, and sensitive filenames before storage.
public final class AdaptiveVocabularyStore: @unchecked Sendable {
    public static let defaultMaxStoredEntries = 2_000
    public static let singleHitRetentionSeconds: TimeInterval = 14 * 24 * 60 * 60
    private static let maxAffinityKeysPerEntry = 8

    private let storage: ConfigStorage
    private let storageKey: String
    private let maxStoredEntries: Int
    private let lock = NSLock()
    private var entries: [AdaptiveVocabEntry]

    public init(
        storage: ConfigStorage,
        storageKey: String = SmallDiffStorageKeys.adaptiveVocabulary,
        maxStoredEntries: Int = defaultMaxStoredEntries
    ) {
        self.storage = storage
        self.storageKey = storageKey
        self.maxStoredEntries = max(32, maxStoredEntries)
        self.entries = Self.load(from: storage, key: storageKey)
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func reloadFromStorage() {
        let loaded = Self.load(from: storage, key: storageKey)
        lock.lock()
        entries = loaded
        lock.unlock()
    }

    public func allEntries(now: Date = Date()) -> [AdaptiveVocabEntry] {
        lock.lock()
        let sorted = entries.sorted { lhs, rhs in
            Self.score(lhs, context: nil, liveSet: [], topicSet: [], now: now)
                > Self.score(rhs, context: nil, liveSet: [], topicSet: [], now: now)
        }
        lock.unlock()
        return sorted
    }

    /// Records sanitized short terms observed in the active window or explicitly corrected by the user.
    @discardableResult
    public func record(
        terms: [String],
        source: AdaptiveVocabSource,
        appBundleID: String? = nil,
        topicKeys: [String] = [],
        now: Date = Date()
    ) -> Int {
        guard !terms.isEmpty else { return 0 }

        var sanitized: [String] = []
        var seenInBatch = Set<String>()
        for raw in terms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { continue }
            let key = trimmed.lowercased()
            if seenInBatch.insert(key).inserted {
                sanitized.append(trimmed)
            }
        }
        guard !sanitized.isEmpty else { return 0 }

        let cleanApp = appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveApp = (cleanApp?.isEmpty == false) ? cleanApp : nil
        let normalizedTopics = VocabularyContext.normalizeKeys(topicKeys, limit: 6)

        let snapshot: [AdaptiveVocabEntry]
        lock.lock()
        pruneStaleLocked(now: now)

        var indexByKey: [String: Int] = [:]
        indexByKey.reserveCapacity(entries.count)
        for (idx, entry) in entries.enumerated() {
            indexByKey[entry.term.lowercased()] = idx
        }

        for term in sanitized {
            let key = term.lowercased()
            if let idx = indexByKey[key] {
                var existing = entries[idx]
                existing.hits = min(existing.hits + 1, 99_999)
                existing.lastSeenAt = now
                if source == .userCorrection {
                    existing.source = .userCorrection
                    existing.term = term // User's explicit correction casing always wins.
                } else if existing.source != .userCorrection && hasMoreSpecificCasing(term, than: existing.term) {
                    existing.term = term
                }
                if let effectiveApp {
                    Self.incrementAffinity(&existing.appHits, key: effectiveApp)
                }
                for topic in normalizedTopics {
                    Self.incrementAffinity(&existing.topicHits, key: topic)
                }
                entries[idx] = existing
            } else {
                var appMap: [String: Int] = [:]
                if let effectiveApp {
                    appMap[effectiveApp] = 1
                }
                var topicMap: [String: Int] = [:]
                for topic in normalizedTopics {
                    topicMap[topic] = 1
                }
                entries.append(
                    AdaptiveVocabEntry(
                        term: term,
                        source: source,
                        hits: 1,
                        lastSeenAt: now,
                        appHits: appMap,
                        topicHits: topicMap
                    )
                )
                indexByKey[key] = entries.count - 1
            }
        }

        trimIfNeededLocked(now: now)
        snapshot = entries
        lock.unlock()

        persist(snapshot)
        return sanitized.count
    }

    /// Context-aware ranking for speech biasing.
    /// Produces the top `limit` terms tailored to the current app, workspace/topic, and visible window:
    /// - Google Gemini Live 1: call with `limit: 1_000`
    /// - Apple On-Device (`DictationTranscriber` / `SFSpeechRecognizer`): call with `limit: 100`
    public func rankTerms(
        for context: VocabularyContext = VocabularyContext(),
        limit: Int = 1_000,
        now: Date = Date()
    ) -> [String] {
        guard limit > 0 else { return [] }

        var cleanLive: [String] = []
        var liveSet = Set<String>()
        for raw in context.liveTerms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { continue }
            let key = trimmed.lowercased()
            if liveSet.insert(key).inserted {
                cleanLive.append(trimmed)
            }
        }
        let topicSet = Set(context.topicKeys)

        lock.lock()
        let currentEntries = entries
        lock.unlock()

        // Reserve at most half the budget for fresh unseen live-screen terms on tight caps (e.g. Apple's 100),
        // so high-priority user corrections and strong app-affinity terms are never crowded out.
        let liveBudget = min(cleanLive.count, max(16, min(200, limit / 2)))
        var result: [String] = []
        result.reserveCapacity(min(limit, currentEntries.count + liveBudget))
        var emitted = Set<String>()

        // 1. Score all active stored entries against the current conversation context.
        var scored: [(term: String, score: Double)] = []
        scored.reserveCapacity(currentEntries.count)
        for entry in currentEntries {
            if entry.source == .windowContext && entry.hits <= 1 &&
                now.timeIntervalSince(entry.lastSeenAt) > Self.singleHitRetentionSeconds {
                continue
            }
            let s = Self.score(
                entry,
                context: context,
                liveSet: liveSet,
                topicSet: topicSet,
                now: now
            )
            scored.append((entry.term, s))
        }
        scored.sort { $0.score > $1.score }

        // 2. First emit top stored terms that directly match the current screen or are explicit user corrections
        //    in this app/topic, then interleave fresh live-screen terms, then remaining ranked personal vocab.
        let pinnedThreshold = 150.0
        for item in scored where item.score >= pinnedThreshold {
            guard result.count < limit else { return result }
            if emitted.insert(item.term.lowercased()).inserted {
                result.append(item.term)
            }
        }

        var liveAdded = 0
        for term in cleanLive {
            guard result.count < limit, liveAdded < liveBudget else { break }
            if emitted.insert(term.lowercased()).inserted {
                result.append(term)
                liveAdded += 1
            }
        }

        for item in scored {
            guard result.count < limit else { return result }
            if emitted.insert(item.term.lowercased()).inserted {
                result.append(item.term)
            }
        }

        // If capacity remains and there were extra live terms beyond `liveBudget`, append them too.
        for term in cleanLive {
            guard result.count < limit else { return result }
            if emitted.insert(term.lowercased()).inserted {
                result.append(term)
            }
        }

        return result
    }

    public func topTerms(limit: Int = 300, now: Date = Date()) -> [String] {
        rankTerms(for: VocabularyContext(), limit: limit, now: now)
    }

    public func remove(term: String) {
        let key = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        let snapshot: [AdaptiveVocabEntry]
        lock.lock()
        entries.removeAll { $0.term.lowercased() == key }
        snapshot = entries
        lock.unlock()
        persist(snapshot)
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
        storage.set(nil, forKey: storageKey)
    }

    // MARK: - Scoring & Maintenance

    private static func incrementAffinity(_ map: inout [String: Int], key: String) {
        map[key, default: 0] = min(map[key, default: 0] + 1, 99_999)
        if map.count > maxAffinityKeysPerEntry {
            let trimmed = map.sorted { $0.value > $1.value }.prefix(maxAffinityKeysPerEntry)
            map = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
    }

    private func pruneStaleLocked(now: Date) {
        entries.removeAll { entry in
            entry.source == .windowContext
                && entry.hits <= 1
                && now.timeIntervalSince(entry.lastSeenAt) > Self.singleHitRetentionSeconds
        }
    }

    private func trimIfNeededLocked(now: Date) {
        guard entries.count > maxStoredEntries else { return }
        entries.sort { lhs, rhs in
            Self.score(lhs, context: nil, liveSet: [], topicSet: [], now: now)
                > Self.score(rhs, context: nil, liveSet: [], topicSet: [], now: now)
        }
        entries = Array(entries.prefix(maxStoredEntries))
    }

    /// Clean, interpretable contextual-frecency score:
    /// - Live screen exact hit: +200
    /// - User correction provenance: +120 (ASR previously misheard this term)
    /// - Same-app affinity: +45 * log2(1 + appHits)
    /// - Same-topic/workspace affinity: +60 * log2(1 + matchedTopicHits)
    /// - Base frecency: +15 * log2(1 + hits) * recencyDecay
    private static func score(
        _ entry: AdaptiveVocabEntry,
        context: VocabularyContext?,
        liveSet: Set<String>,
        topicSet: Set<String>,
        now: Date
    ) -> Double {
        let key = entry.term.lowercased()
        let ageDays = max(0, now.timeIntervalSince(entry.lastSeenAt) / 86_400.0)
        let halfLifeDays: Double = entry.source == .userCorrection ? 30.0 : 7.0
        let recency = 1.0 / (1.0 + ageDays / halfLifeDays)

        var total = 15.0 * log2(Double(entry.hits) + 1.0) * recency

        if entry.source == .userCorrection {
            total += 120.0
        }

        if liveSet.contains(key) {
            total += 200.0
        }

        if let appID = context?.appBundleID, let count = entry.appHits[appID], count > 0 {
            total += 45.0 * log2(Double(count) + 1.0)
        }

        if !topicSet.isEmpty, !entry.topicHits.isEmpty {
            var matchedHits = 0
            for topic in topicSet {
                if let count = entry.topicHits[topic] {
                    matchedHits += count
                }
            }
            if matchedHits > 0 {
                total += 60.0 * log2(Double(matchedHits) + 1.0)
            }
        }

        return total
    }

    private func hasMoreSpecificCasing(_ candidate: String, than existing: String) -> Bool {
        let candUpper = candidate.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        let existUpper = existing.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        return candUpper > existUpper
    }

    private func persist(_ snapshot: [AdaptiveVocabEntry]) {
        if let data = try? JSONEncoder().encode(snapshot) {
            storage.set(data, forKey: storageKey)
        }
    }

    private static func load(from storage: ConfigStorage, key: String) -> [AdaptiveVocabEntry] {
        guard let data = storage.data(forKey: key),
              let decoded = try? JSONDecoder().decode([AdaptiveVocabEntry].self, from: data) else {
            return []
        }
        return decoded.filter { ContextTermExtractor.isSafeVocabularyTerm($0.term) }
    }
}

/// Passively learns corrected terms when a user edits a freshly dictated phrase
/// (e.g. `"Say Key"` -> `"SayKey"`, `"跟蓝周说一下"` -> `"跟蓝舟说一下"` -> `"蓝舟"`).
///
/// Bitter-Lesson design: accepts a pluggable word tokenizer (Apple's native `NLTokenizer(unit: .word)`
/// on macOS/iOS for zero-heuristic English + Chinese segmentation) and runs a minimal LCS diff.
public enum PostDictationEditLearner {
    public typealias WordTokenizer = (String) -> [String]

    public static func extractCorrectedTerms(
        insertedText: String,
        updatedFieldText: String,
        limit: Int = 6,
        tokenize: WordTokenizer? = nil
    ) -> [String] {
        let original = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullUpdated = updatedFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty, !fullUpdated.isEmpty, original != fullUpdated else { return [] }

        let editedSlice = isolateEditedSlice(inserted: original, updatedField: fullUpdated)
        guard !editedSlice.isEmpty, editedSlice != original else { return [] }

        let tokenizer = tokenize ?? Self.defaultTokenize
        let origTokens = tokenizer(original)
        let editTokens = tokenizer(editedSlice)
        guard !origTokens.isEmpty, !editTokens.isEmpty else { return [] }

        // Compute LCS of word tokens to isolate localized edits without fragile string heuristics.
        let ops = diffTokens(origTokens, editTokens)
        let equalCount = ops.reduce(0) { acc, op in
            if case .equal = op { return acc + 1 }
            return acc
        }
        // Require the user actually edited THIS utterance rather than clearing/pasting an unrelated text.
        // Exception: very short single-term utterances (1-2 tokens) replaced cleanly (e.g. "Say Key" -> "SayKey").
        let maxTokens = max(origTokens.count, editTokens.count)
        let compactSame = compactNormalized(original) == compactNormalized(editedSlice)
        let overlapRatio = Double(equalCount) / Double(max(1, maxTokens))
        if maxTokens > 2 && overlapRatio < 0.35 && !compactSame {
            return []
        }

        var results: [String] = []
        var seen = Set<String>()

        func accept(_ raw: String) {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?\"'`()[]{}<>，。！？；：（）【】《》“”‘’、"))
            guard !trimmed.isEmpty, results.count < limit else { return }
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                results.append(trimmed)
            }
        }

        // Walk contiguous delete+insert hunks: a localized 1-3 token replacement is a direct correction.
        var i = 0
        while i < ops.count {
            if case .equal = ops[i] {
                i += 1
                continue
            }
            var deleted: [String] = []
            var inserted: [String] = []
            while i < ops.count {
                switch ops[i] {
                case .delete(let tok):
                    deleted.append(tok)
                    i += 1
                case .insert(let tok):
                    inserted.append(tok)
                    i += 1
                case .equal:
                    break
                }
                if i < ops.count, case .equal = ops[i] {
                    break
                }
            }

            guard !deleted.isEmpty, !inserted.isEmpty else { continue }
            guard deleted.count <= 3, inserted.count <= 2 else { continue }

            let deletedPhrase = joinTokens(deleted)
            let insertedPhrase = joinTokens(inserted)
            guard deletedPhrase != insertedPhrase else { continue }

            // Learn when the edit is a casing/spacing merge (e.g. "Say Key" -> "SayKey"),
            // a CJK word substitution (from NLTokenizer), a capitalized proper noun, or a code token.
            let isSpacingOrCasingFix = compactNormalized(deletedPhrase) == compactNormalized(insertedPhrase)
            let isCJKWordFix = insertedPhrase.unicodeScalars.contains(where: isCJKScalar)
                && insertedPhrase.count >= 2 && insertedPhrase.count <= 8
            let isProperOrCode = ContextTermExtractor.isCodeOrAcronymToken(insertedPhrase)
                || inserted.contains(where: { $0.first?.isUppercase == true })

            if isSpacingOrCasingFix || isCJKWordFix || isProperOrCode {
                accept(insertedPhrase)
            }
        }

        return results
    }

    // MARK: - Minimal Token LCS & Slicing

    private enum TokenOp {
        case equal(String)
        case delete(String)
        case insert(String)
    }

    private static func diffTokens(_ a: [String], _ b: [String]) -> [TokenOp] {
        let m = a.count
        let n = b.count
        // Guard pathological huge inputs.
        guard m <= 200, n <= 200 else { return [] }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var ops: [TokenOp] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                ops.append(.equal(a[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                ops.append(.delete(a[i]))
                i += 1
            } else {
                ops.append(.insert(b[j]))
                j += 1
            }
        }
        while i < m {
            ops.append(.delete(a[i]))
            i += 1
        }
        while j < n {
            ops.append(.insert(b[j]))
            j += 1
        }
        return ops
    }

    private static func isolateEditedSlice(inserted: String, updatedField: String) -> String {
        if updatedField.count <= max(inserted.count * 2, 160) {
            return updatedField
        }
        let anchorLen = min(8, max(3, inserted.count / 4))
        let prefixAnchor = String(inserted.prefix(anchorLen))
        if let range = updatedField.range(of: prefixAnchor) {
            let start = range.lowerBound
            let span = min(updatedField.distance(from: start, to: updatedField.endIndex), inserted.count + 80)
            let end = updatedField.index(start, offsetBy: span)
            return String(updatedField[start..<end])
        }
        let tailLen = min(updatedField.count, inserted.count + 80)
        return String(updatedField.suffix(tailLen))
    }

    /// Fallback cross-platform tokenizer when `NLTokenizer` is not provided (e.g. Linux tests).
    private static func defaultTokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in text {
            if ch.isWhitespace || ",.;:!?\"'`()[]{}<>，。！？；：（）【】《》“”‘’、".contains(ch) {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else if ch.unicodeScalars.allSatisfy(isCJKScalar) {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                tokens.append(String(ch))
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func joinTokens(_ tokens: [String]) -> String {
        var out = ""
        for token in tokens {
            guard !token.isEmpty else { continue }
            if out.isEmpty {
                out = token
            } else if out.unicodeScalars.last.map(isCJKScalar) == true || token.unicodeScalars.first.map(isCJKScalar) == true {
                out += token
            } else {
                out += " " + token
            }
        }
        return out
    }

    private static func compactNormalized(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace }
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF:
            return true
        default:
            return false
        }
    }
}

/// Privacy policy governing which apps, windows, and filenames are strictly excluded
/// from local context harvesting (zero text read, zero terms stored).
public enum SensitiveContextPolicy {
    private static let blockedBundlePrefixes: [String] = [
        "com.1password.",
        "com.agilebits.onepassword",
        "com.bitwarden.",
        "com.dashlane.",
        "com.lastpass.",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "org.keepassxc.",
        "com.authy.",
        "com.yubico.",
        "com.apple.systempreferences",
        "com.apple.SystemSettings"
    ]

    private static let blockedTitleKeywords: [String] = [
        "1password", "bitwarden", "keychain", "passkey", "password",
        "incognito", "inprivate", "private browsing", "无痕", "隐私浏览",
        "online banking", "网银", "credit card", "信用卡"
    ]

    private static let sensitiveFileExtensions: Set<String> = [
        "pem", "key", "p12", "pfx", "jks", "keystore", "kdbx", "crt", "cer", "der"
    ]

    public static func shouldSkipContextHarvest(bundleID: String?, windowTitle: String?) -> Bool {
        if let bundle = bundleID?.lowercased(), !bundle.isEmpty {
            if blockedBundlePrefixes.contains(where: { bundle.hasPrefix($0) }) {
                return true
            }
        }
        if let title = windowTitle?.lowercased(), !title.isEmpty {
            if blockedTitleKeywords.contains(where: { title.contains($0) }) {
                return true
            }
        }
        return false
    }

    public static func isSensitiveFilename(_ filename: String) -> Bool {
        let lower = filename.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if lower == ".env" || lower.hasPrefix(".env.") || lower.hasSuffix(".env") {
            return true
        }
        if lower.contains("secret") || lower.contains("credential") || lower.contains("passwd")
            || lower.contains("password") || lower.contains("id_rsa") || lower.contains("id_ed25519")
            || lower.contains("private_key") || lower.contains("token") {
            return true
        }
        if let dotIdx = lower.lastIndex(of: ".") {
            let ext = String(lower[lower.index(after: dotIdx)...])
            if sensitiveFileExtensions.contains(ext) {
                return true
            }
        }
        return false
    }
}
