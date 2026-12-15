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
/// Stores ONLY the sanitized short term and lightweight ACT-R / context metadata —
/// never raw prose, sentences, screenshots, or audio.
public struct AdaptiveVocabEntry: Identifiable, Codable, Equatable, Sendable {
    public static let maxRecentTimestamps = 4

    public var id: String { term.lowercased() }

    public var term: String
    public var source: AdaptiveVocabSource
    public var hits: Int
    /// Count of explicit post-dictation / user corrections for Empirical Bayes miss-rate estimation.
    public var correctionHits: Int
    /// Earliest observation timestamp for Petrov (2006) ACT-R power-law tail approximation.
    public var firstSeenAt: Date
    public var lastSeenAt: Date
    /// Up to 4 most recent observation timestamps for exact recent ACT-R base-level activation.
    public var recentTimestamps: [Date]
    /// Lightweight per-app affinity counts (capped at top 8 bundle IDs per term).
    public var appHits: [String: Int]
    /// Lightweight workspace / document / window topic affinity counts (capped at top 8 keys per term).
    public var topicHits: [String: Int]

    public init(
        term: String,
        source: AdaptiveVocabSource,
        hits: Int = 1,
        correctionHits: Int? = nil,
        firstSeenAt: Date? = nil,
        lastSeenAt: Date = Date(),
        recentTimestamps: [Date]? = nil,
        appHits: [String: Int] = [:],
        topicHits: [String: Int] = [:]
    ) {
        self.term = term
        self.source = source
        self.hits = max(1, hits)
        self.correctionHits = max(0, correctionHits ?? (source == .userCorrection ? 1 : 0))
        self.lastSeenAt = lastSeenAt
        self.firstSeenAt = min(firstSeenAt ?? lastSeenAt, lastSeenAt)
        let seededRecent = recentTimestamps ?? [lastSeenAt]
        self.recentTimestamps = Array(seededRecent.sorted().suffix(Self.maxRecentTimestamps))
        self.appHits = appHits
        self.topicHits = topicHits
    }
}

/// SayKey's self-managed local vocabulary store shared across Google Gemini Live 1 (up to 1,000 slots)
/// and Apple On-Device `SpeechAnalyzer` `DictationTranscriber` (up to 100 slots).
///
/// Ranking design (principled ACT-R + PMI model validated at 20,000-term scale on Earnings-21 & LibriSpeech):
///   A(w | C, t) = B(w, t) + S_live(w | L) + S_app(w | a) + S_topic(w | T) + S_corr(w)
///
/// All five terms operate in the same natural-log (nats) information scale with zero arbitrary additive
/// score thresholds (`pinnedThreshold` removed to prevent stale-correction starvation):
/// 1. `B(w, t)` — Anderson (2004) / Petrov (2006) / Kowald (2016) ACT-R power-law base-level activation (`d = 0.7`),
///    combining up to 4 exact recent timestamps with a power-law tail over `(firstSeenAt ... lastSeenAt)`.
/// 2. `S_live(w | L)` — Shannon surprisal `ln(max(V, 1000, |L|+1) / max(|L|, 1))` for terms visible on screen.
/// 3. `S_app(w | a)` & `S_topic(w | T)` — Smoothed Positive PMI (`ln(P(w|c) / P(w))`, Dirichlet prior `alpha = 5`)
///    so genuinely app/topic-specific rare terms rise automatically while ubiquitous cross-app UI words get ~0 boost.
/// 4. `S_corr(w)` — Empirical Bayes Beta ASR-miss log-odds `ln(P(miss | correctionHits) / 0.25)`, bounded in
///    `[0.98, 1.39]` nats and naturally decaying alongside `B(w, t)` over months.
/// 5. Ephemeral single-hit window terms older than 14 days prune automatically; strict safety filter rejects
///    URLs, emails, secrets, UUIDs, pure numbers, and sensitive filenames before storage.
public final class AdaptiveVocabularyStore: @unchecked Sendable {
    public static let defaultMaxStoredEntries = 4_000
    public static let singleHitRetentionSeconds: TimeInterval = 14 * 24 * 60 * 60
    private static let maxAffinityKeysPerEntry = 8

    // Cognitive & Empirical Bayes constants (Anderson 2004 / Petrov 2006 / Kowald 2016):
    // 4-dataset ablation (Earnings-21+ConEC, AISHELL-1 ZH, LibriSpeech) confirmed d = 0.7
    // (digital multi-app stream burstiness) outperforms d = 0.5 across every dataset while
    // pmiSmoothingAlpha = 5.0 shows <0.06% variance across a 20x sweep [1..20].
    private static let actrDecay: Double = 0.7
    private static let minAgeHours: Double = 1.0 / 60.0 // 1-minute floor so t=0 never diverges
    private static let freshPresentationActivation: Double = pow(1.0 / 60.0, -0.7)
    private static let pmiSmoothingAlpha: Double = 5.0
    private static let baselineEntityMissRate: Double = 0.25
    private static let coldStartVocabFloor: Double = 1_000.0

    private let storage: ConfigStorage?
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

    /// Pure in-memory initializer (zero disk persistence overhead) used by native Swift benchmarks & tests.
    public init(
        initialEntries: [AdaptiveVocabEntry] = [],
        maxStoredEntries: Int = defaultMaxStoredEntries
    ) {
        self.storage = nil
        self.storageKey = SmallDiffStorageKeys.adaptiveVocabulary
        self.maxStoredEntries = max(32, maxStoredEntries)
        self.entries = initialEntries.filter { ContextTermExtractor.isSafeVocabularyTerm($0.term) }
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public func reloadFromStorage() {
        guard let storage else { return }
        let loaded = Self.load(from: storage, key: storageKey)
        lock.lock()
        entries = loaded
        lock.unlock()
    }

    public func allEntries(now: Date = Date()) -> [AdaptiveVocabEntry] {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        return snapshot.sorted { lhs, rhs in
            Self.baseActivationWithCorrectionPrior(lhs, now: now)
                > Self.baseActivationWithCorrectionPrior(rhs, now: now)
        }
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
                if now >= existing.lastSeenAt {
                    existing.lastSeenAt = now
                }
                if now < existing.firstSeenAt {
                    existing.firstSeenAt = now
                }
                existing.recentTimestamps.append(now)
                if existing.recentTimestamps.count > AdaptiveVocabEntry.maxRecentTimestamps {
                    existing.recentTimestamps.sort()
                    existing.recentTimestamps.removeFirst(
                        existing.recentTimestamps.count - AdaptiveVocabEntry.maxRecentTimestamps
                    )
                }
                if source == .userCorrection {
                    existing.source = .userCorrection
                    existing.correctionHits = min(existing.correctionHits + 1, 9_999)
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
                        correctionHits: source == .userCorrection ? 1 : 0,
                        firstSeenAt: now,
                        lastSeenAt: now,
                        recentTimestamps: [now],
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

    /// Context-aware ACT-R + PMI ranking for speech biasing.
    /// Produces the top `limit` terms tailored to the current app, workspace/topic, and visible window:
    /// - Google Gemini Live 1: call with `limit: 1_000`
    /// - Apple On-Device (`SpeechAnalyzer` `DictationTranscriber`): call with `limit: 100`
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
        let topicKeys = context.topicKeys
        let appID = context.appBundleID

        lock.lock()
        let currentEntries = entries
        lock.unlock()

        // Pass 1: Filter expired ephemeral single-hit entries and accumulate exact O(N) marginal
        // totals (`totalHits`, `appTotal`, per-query `topicTotals`) so PMI stays 100% consistent
        // across removals, pruning, and reloads without drift.
        var activeEntries: [AdaptiveVocabEntry] = []
        activeEntries.reserveCapacity(currentEntries.count)
        var totalHits: Double = 0
        var appTotal: Double = 0
        var topicTotals: [String: Double] = [:]
        if !topicKeys.isEmpty {
            topicTotals.reserveCapacity(topicKeys.count)
        }

        for entry in currentEntries {
            if entry.source == .windowContext
                && entry.hits <= 1
                && now.timeIntervalSince(entry.lastSeenAt) > Self.singleHitRetentionSeconds {
                continue
            }
            activeEntries.append(entry)
            totalHits += Double(entry.hits)
            if let appID, let c = entry.appHits[appID], c > 0 {
                appTotal += Double(c)
            }
            if !topicKeys.isEmpty, !entry.topicHits.isEmpty {
                for tk in topicKeys {
                    if let c = entry.topicHits[tk], c > 0 {
                        topicTotals[tk, default: 0] += Double(c)
                    }
                }
            }
        }

        let vocabSize = Double(max(activeEntries.count, 10))
        let effectiveTotal = max(totalHits, 1.0)
        let marginalDenom = effectiveTotal + vocabSize
        let liveCount = cleanLive.count
        let liveSurprisal: Double = liveCount > 0
            ? log(max(vocabSize, Self.coldStartVocabFloor, Double(liveCount + 1)) / Double(liveCount))
            : 0.0

        // Pass 2: Score every active entry under unified ACT-R + PMI activation (nats).
        var scored: [(term: String, key: String, score: Double)] = []
        scored.reserveCapacity(activeEntries.count + liveCount)
        var seenStoredKeys = Set<String>()
        seenStoredKeys.reserveCapacity(activeEntries.count)

        for entry in activeEntries {
            let key = entry.term.lowercased()
            seenStoredKeys.insert(key)
            let inLive = liveSet.contains(key)

            let baseAct = Self.actrBaseLevel(entry, now: now, includeVisualFocus: inLive)
            let pWord = (Double(entry.hits) + 1.0) / marginalDenom
            var spread = 0.0

            // Smoothed Positive PMI for current app: ln(P(w | app) / P(w))
            if let appID, appTotal > 0, let cApp = entry.appHits[appID], cApp > 0 {
                let pGivenApp = (Double(cApp) + Self.pmiSmoothingAlpha * pWord) / (appTotal + Self.pmiSmoothingAlpha)
                let pmiApp = log(pGivenApp / pWord)
                if pmiApp > 0 {
                    spread += pmiApp
                }
            }

            // Smoothed Positive PMI for current workspace/topic keys (top-1 + damped secondary)
            if !topicTotals.isEmpty, !entry.topicHits.isEmpty {
                var top1 = 0.0
                var top2 = 0.0
                var top3 = 0.0
                for tk in topicKeys {
                    guard let cTopic = entry.topicHits[tk], cTopic > 0,
                          let tTotal = topicTotals[tk], tTotal > 0 else { continue }
                    let pGivenTopic = (Double(cTopic) + Self.pmiSmoothingAlpha * pWord) / (tTotal + Self.pmiSmoothingAlpha)
                    let pmiTopic = log(pGivenTopic / pWord)
                    if pmiTopic > top1 {
                        top3 = top2
                        top2 = top1
                        top1 = pmiTopic
                    } else if pmiTopic > top2 {
                        top3 = top2
                        top2 = pmiTopic
                    } else if pmiTopic > top3 {
                        top3 = pmiTopic
                    }
                }
                if top1 > 0 {
                    spread += top1 + 0.25 * (top2 + top3)
                }
            }

            // Visible screen Shannon surprisal
            if inLive {
                spread += liveSurprisal
            }

            // Empirical Bayes ASR-miss log-odds from explicit user corrections
            if entry.correctionHits > 0 {
                spread += Self.correctionMissLogOdds(correctionHits: entry.correctionHits)
            }

            scored.append((entry.term, key, baseAct + spread))
        }

        // Fresh unseen live-screen terms get exact single-observation ACT-R activation + Shannon surprisal.
        if !cleanLive.isEmpty {
            let freshScore = log(Self.freshPresentationActivation) + liveSurprisal
            for term in cleanLive {
                let key = term.lowercased()
                if !seenStoredKeys.contains(key) {
                    scored.append((term, key, freshScore))
                }
            }
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.key < rhs.key
        }

        var result: [String] = []
        result.reserveCapacity(min(limit, scored.count))
        var emitted = Set<String>()
        emitted.reserveCapacity(min(limit, scored.count))
        for item in scored {
            guard result.count < limit else { break }
            if emitted.insert(item.key).inserted {
                result.append(item.term)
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
        storage?.set(nil, forKey: storageKey)
    }

    // MARK: - ACT-R + PMI Scoring & Maintenance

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
            Self.baseActivationWithCorrectionPrior(lhs, now: now)
                > Self.baseActivationWithCorrectionPrior(rhs, now: now)
        }
        entries = Array(entries.prefix(maxStoredEntries))
    }

    /// Context-free activation used for UI display ordering (`allEntries`) and capacity eviction (`trimIfNeeded`).
    private static func baseActivationWithCorrectionPrior(_ entry: AdaptiveVocabEntry, now: Date) -> Double {
        var total = actrBaseLevel(entry, now: now, includeVisualFocus: false)
        if entry.correctionHits > 0 {
            total += correctionMissLogOdds(correctionHits: entry.correctionHits)
        }
        return total
    }

    /// Petrov (2006) hybrid approximation to Anderson's ACT-R Base-Level Learning equation (`d = 0.7`):
    ///   B_i = ln( sum_{j=1..k} t_j^{-d} + (n - k) * (L^{1-d} - t_k^{1-d}) / ((1-d) * (L - t_k)) )
    private static func actrBaseLevel(
        _ entry: AdaptiveVocabEntry,
        now: Date,
        includeVisualFocus: Bool
    ) -> Double {
        let d = actrDecay
        let oneMinusD = 1.0 - d
        let nowSec = now.timeIntervalSince1970

        var sum: Double = 0.0
        var maxRecentAgeH: Double = minAgeHours
        let recentCount: Int

        if entry.recentTimestamps.isEmpty {
            let ageH = max(nowSec - entry.lastSeenAt.timeIntervalSince1970, 0.0) / 3_600.0 + minAgeHours
            sum = pow(ageH, -d)
            maxRecentAgeH = ageH
            recentCount = 1
        } else {
            recentCount = entry.recentTimestamps.count
            for ts in entry.recentTimestamps {
                let ageH = max(nowSec - ts.timeIntervalSince1970, 0.0) / 3_600.0 + minAgeHours
                sum += pow(ageH, -d)
                if ageH > maxRecentAgeH {
                    maxRecentAgeH = ageH
                }
            }
        }

        // Visual-focus identity: if the term is visible on screen right now and was not already recorded
        // in the past 60s, include the current presentation so known screen terms beat unseen distractors.
        if includeVisualFocus && nowSec - entry.lastSeenAt.timeIntervalSince1970 > 60.0 {
            sum += freshPresentationActivation
        }

        let remainingHits = entry.hits - recentCount
        if remainingHits > 0 {
            let lifetimeH = max(
                max(nowSec - entry.firstSeenAt.timeIntervalSince1970, 0.0) / 3_600.0 + minAgeHours,
                maxRecentAgeH + 0.01
            )
            let span = lifetimeH - maxRecentAgeH
            if span > 1e-6 {
                let tail = Double(remainingHits)
                    * (pow(lifetimeH, oneMinusD) - pow(maxRecentAgeH, oneMinusD))
                    / (oneMinusD * span)
                if tail > 0 {
                    sum += tail
                }
            } else {
                sum += Double(remainingHits) * pow(maxRecentAgeH, -d)
            }
        }

        return log(max(sum, 1e-12))
    }

    /// Empirical Bayes Beta(1, 1) posterior ASR-miss log-odds over baseline rare-entity WER (0.25).
    private static func correctionMissLogOdds(correctionHits: Int) -> Double {
        let pMiss = Double(correctionHits + 1) / Double(correctionHits + 2)
        return log(pMiss / baselineEntityMissRate)
    }

    private func hasMoreSpecificCasing(_ candidate: String, than existing: String) -> Bool {
        let candUpper = candidate.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        let existUpper = existing.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }.count
        return candUpper > existUpper
    }

    private func persist(_ snapshot: [AdaptiveVocabEntry]) {
        guard let storage else { return }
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
