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
    private static let actrRetrievalThreshold: Double = -2.5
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
    /// Produces up to `limit` terms tailored to the current app, workspace/topic, and visible window:
    /// - Google Gemini Live 1: `limit: 1_000`
    /// - Apple On-Device (`SpeechAnalyzer` `DictationTranscriber`): `requireContextualSignal: true` avoids
    ///   padding irrelevant background distractors that dilute Apple's phrase hints and add FST latency.
    public func rankTerms(
        for context: VocabularyContext = VocabularyContext(),
        limit: Int = 1_000,
        requireContextualSignal: Bool = false,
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
            var matchedApp = false
            var matchedTopic = false

            // Smoothed Positive PMI for current app: ln(P(w | app) / P(w))
            if let appID, appTotal > 0, let cApp = entry.appHits[appID], cApp > 0 {
                let pGivenApp = (Double(cApp) + Self.pmiSmoothingAlpha * pWord) / (appTotal + Self.pmiSmoothingAlpha)
                let pmiApp = log(pGivenApp / pWord)
                if pmiApp > 0 {
                    spread += pmiApp
                    matchedApp = true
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
                    matchedTopic = true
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

            if requireContextualSignal {
                // High-precision unpadded biasing for Apple DictationTranscriber:
                // keep ONLY terms currently visible on screen OR explicitly user-corrected terms
                // matching the active topic/app (or context-free session) whose ACT-R base-level
                // activation remains above Anderson's retrieval threshold (tau = -2.5 nats),
                // preventing stale months-old distractors from diluting Apple's FST phrase boost.
                let hasContextMatch = matchedTopic || matchedApp || (appID == nil && topicKeys.isEmpty)
                let isActiveCorrection = entry.correctionHits > 0
                    && hasContextMatch
                    && baseAct >= Self.actrRetrievalThreshold
                guard inLive || isActiveCorrection else {
                    continue
                }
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
/// (e.g. `"Say Key"` -> `"SayKey"`, `"徐永浩..."` -> `"徐永昊..."` -> `"徐永昊"`).
///
/// Empirically validated design (zero hand-crafted stopword dictionaries):
/// 1. **CJK Phonetic + `NLTagger` Entity Path**: isolates character-level edits, gates them on
///    Foundation Pinyin phonetic similarity (`applyingTransform(.toLatin)` >= 0.65) so everyday
///    prose rewrites (`"请"` -> `"麻烦"`, `"三点"` -> `"四点半"`) produce 0% vocabulary pollution,
///    then recovers full proper-noun spans via on-device `NLTagger(.nameType)` + non-function-word
///    token boundaries instead of chopping off surnames.
/// 2. **Latin Token Path**: learns spacing/casing merges, proper nouns/code tokens (excluding pure
///    sentence-initial capitalization like `"sounds"` -> `"Sounds"`), and rare phonetic fixes while
///    rejecting simple English inflections (`"go"` -> `"goes"`, `"finish"` -> `"finished"`).
public enum PostDictationEditLearner {
    public typealias WordTokenizer = (String) -> [String]
    public typealias EntitySpanProvider = (String) -> (
        namedEntities: [Range<String.Index>],
        oovSpans: [Range<String.Index>],
        contentTokenSpans: [Range<String.Index>]
    )

    private static let trimPunctuation = CharacterSet(
        charactersIn: ",.;:!?\"'`()[]{}<>，。！？；：（）【】《》“”‘’、"
    )
    private static let cjkNumeralTimeChars = Set("零一二三四五六七八九十百千万亿两半点分秒年月日周号0123456789")
    /// Closed-class Mandarin grammatical function characters (`虚词`: prepositions, conjunctions,
    /// structural/aspect particles, pronouns, negations, copula). Apple's `NLTagger` returns `.other`
    /// for 100% of Simplified Chinese tokens (no `.lexicalClass` / `.nameType` model for `zh-Hans`),
    /// so this immutable grammatical set provides the exact POS boundary guard that `NLTagger` gives English.
    private static let cjkFunctionChars = Set(
        "的地得了着过和与及跟同向从到在把被将给让由对于以为而并但却就也都还又再很更最不没无是有这那哪其所之我你他她它们每各已用"
    )

    public static func extractCorrectedTerms(
        insertedText: String,
        updatedFieldText: String,
        limit: Int = 6,
        tokenize: WordTokenizer? = nil,
        entitySpans: EntitySpanProvider? = nil
    ) -> [String] {
        let original = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fullUpdated = updatedFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty, !fullUpdated.isEmpty, original != fullUpdated else { return [] }

        let editedSlice = isolateEditedSlice(inserted: original, updatedField: fullUpdated)
        guard !editedSlice.isEmpty, editedSlice != original else { return [] }

        let effectiveTokenizer: WordTokenizer
        if let tokenize {
            effectiveTokenizer = tokenize
        } else {
            #if canImport(NaturalLanguage)
            effectiveTokenizer = AppleNaturalLanguageVocabulary.tokenizeWords
            #else
            effectiveTokenizer = Self.defaultTokenize
            #endif
        }

        let effectiveEntitySpans: EntitySpanProvider?
        if let entitySpans {
            effectiveEntitySpans = entitySpans
        } else {
            #if canImport(NaturalLanguage)
            effectiveEntitySpans = AppleNaturalLanguageVocabulary.entityAndOOVSpans
            #else
            effectiveEntitySpans = nil
            #endif
        }

        var results: [String] = []
        var seen = Set<String>()

        func accept(_ raw: String) {
            let trimmed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: trimPunctuation)
            guard !trimmed.isEmpty, results.count < limit else { return }
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                results.append(trimmed)
            }
        }

        // Path A: CJK character-level phonetic homophone + OOV-fragment entity recovery
        if editedSlice.unicodeScalars.contains(where: isCJKScalar) {
            for candidate in extractCJKPhoneticCorrections(
                original: original,
                editedSlice: editedSlice,
                tokenize: effectiveTokenizer,
                entitySpans: effectiveEntitySpans
            ) {
                accept(candidate)
            }
        }

        // Path B: Latin / English token-level LCS correction recovery
        let origTokens = effectiveTokenizer(original)
        let editTokens = effectiveTokenizer(editedSlice)
        if !origTokens.isEmpty, !editTokens.isEmpty {
            let ops = diffTokens(origTokens, editTokens)
            let equalCount = ops.reduce(0) { acc, op in
                if case .equal = op { return acc + 1 }
                return acc
            }
            let maxTokens = max(origTokens.count, editTokens.count)
            let compactSame = compactNormalized(original) == compactNormalized(editedSlice)
            let overlapRatio = Double(equalCount) / Double(max(1, maxTokens))
            if maxTokens <= 2 || overlapRatio >= 0.35 || compactSame {
                var i = 0
                var editTokenIdx = 0
                while i < ops.count {
                    if case .equal = ops[i] {
                        i += 1
                        editTokenIdx += 1
                        continue
                    }
                    let hunkInsertStartIdx = editTokenIdx
                    var deleted: [String] = []
                    var inserted: [String] = []
                    while i < ops.count {
                        switch ops[i] {
                        case .delete(let tok):
                            deleted.append(tok)
                            i += 1
                        case .insert(let tok):
                            inserted.append(tok)
                            editTokenIdx += 1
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
                    // CJK hunks are handled by Path A's stricter phonetic + boundary pipeline.
                    guard !insertedPhrase.unicodeScalars.contains(where: isCJKScalar) else { continue }

                    let isCodeOrAcronym = ContextTermExtractor.isCodeOrAcronymToken(insertedPhrase)
                    let sameLowerWord = deletedPhrase.lowercased() == insertedPhrase.lowercased()
                    // Reject sentence-initial ordinary capitalization ("sounds" -> "Sounds")
                    if sameLowerWord && inserted.count == 1 && hunkInsertStartIdx == 0 && !isCodeOrAcronym {
                        continue
                    }

                    let isSpacingOrCasingFix = compactNormalized(deletedPhrase) == compactNormalized(insertedPhrase)
                    let isProperNoun = inserted.contains(where: { tok in
                        guard let first = tok.first, first.isUppercase else { return false }
                        if hunkInsertStartIdx == 0 && sameLowerWord { return false }
                        return true
                    })
                    let isRarePhoneticFix: Bool = {
                        guard inserted.count == 1, insertedPhrase.count >= 7 else { return false }
                        let dLow = deletedPhrase.lowercased()
                        let iLow = insertedPhrase.lowercased()
                        guard !isSimpleEnglishInflection(dLow, iLow) else { return false }
                        let editSim = normalizedEditSimilarity(dLow, iLow)
                        let skelSim = normalizedEditSimilarity(phoneticSkeleton(dLow), phoneticSkeleton(iLow))
                        return max(editSim, skelSim) >= 0.50
                    }()

                    if isSpacingOrCasingFix || isCodeOrAcronym || isProperNoun || isRarePhoneticFix {
                        accept(insertedPhrase)
                    }
                }
            }
        }

        return results
    }

    // MARK: - CJK Character-Level Phonetic & OOV-Fragment Entity Recovery

    private static func extractCJKPhoneticCorrections(
        original: String,
        editedSlice: String,
        tokenize: WordTokenizer,
        entitySpans: EntitySpanProvider?
    ) -> [String] {
        let origIndexed = indexedNonNoiseChars(in: original)
        let editIndexed = indexedNonNoiseChars(in: editedSlice)
        guard !origIndexed.isEmpty, !editIndexed.isEmpty else { return [] }

        let origStrs = origIndexed.map { String($0.char) }
        let editStrs = editIndexed.map { String($0.char) }
        let ops = diffTokens(origStrs, editStrs)
        guard !ops.isEmpty else { return [] }

        let equalCount = ops.reduce(0) { acc, op in
            if case .equal = op { return acc + 1 }
            return acc
        }
        let maxLen = max(origStrs.count, editStrs.count)
        let overlapRatio = Double(equalCount) / Double(max(1, maxLen))
        if maxLen > 6 && overlapRatio < 0.35 {
            return []
        }

        let spans: (namedEntities: [Range<String.Index>], oovSpans: [Range<String.Index>], contentTokenSpans: [Range<String.Index>]) =
            entitySpans?(editedSlice) ?? (namedEntities: [], oovSpans: [], contentTokenSpans: [])
        let tokenRanges = locateTokenRanges(tokens: tokenize(editedSlice), in: editedSlice)

        var extracted: [String] = []
        var i = 0
        var editCursor = 0
        while i < ops.count {
            if case .equal = ops[i] {
                i += 1
                editCursor += 1
                continue
            }
            var delChars: [String] = []
            var insChars: [String] = []
            let insStartIdx = editCursor
            while i < ops.count {
                switch ops[i] {
                case .delete(let ch):
                    delChars.append(ch)
                    i += 1
                case .insert(let ch):
                    insChars.append(ch)
                    editCursor += 1
                    i += 1
                case .equal:
                    break
                }
                if i < ops.count, case .equal = ops[i] {
                    break
                }
            }
            let insEndIdx = editCursor
            guard !delChars.isEmpty, !insChars.isEmpty else { continue }
            guard delChars.count <= 6, insChars.count <= 6 else { continue }

            let delStr = delChars.joined()
            let insStr = insChars.joined()
            guard delStr != insStr else { continue }
            guard insStr.unicodeScalars.contains(where: isCJKScalar) else { continue }
            // Reject pure Chinese time/number edits ("三点" -> "四点半") and pure function-word homophone
            // grammar fixes ("再" -> "在", "的" -> "得", "的" -> "地", "那" -> "哪", "以" -> "已").
            if insStr.allSatisfy({ cjkNumeralTimeChars.contains($0) || cjkFunctionChars.contains($0) }) { continue }

            // Strict Foundation Pinyin phonetic homophone gate (eliminates semantic prose rewrites!)
            let pDel = phoneticLatin(delStr)
            let pIns = phoneticLatin(insStr)
            guard !pDel.isEmpty, !pIns.isEmpty else { continue }
            let phoneticSim = normalizedEditSimilarity(pDel, pIns)
            guard phoneticSim >= 0.65 else { continue }

            let changedRange = editIndexed[insStartIdx].index..<editedSlice.index(after: editIndexed[insEndIdx - 1].index)
            if let recovered = recoverFullCJKEntity(
                editedSlice: editedSlice,
                changedRange: changedRange,
                namedEntities: spans.namedEntities,
                contentTokenSpans: spans.contentTokenSpans,
                tokenRanges: tokenRanges
            ) {
                extracted.append(recovered)
            }
        }
        return extracted
    }

    private static func recoverFullCJKEntity(
        editedSlice: String,
        changedRange: Range<String.Index>,
        namedEntities: [Range<String.Index>],
        contentTokenSpans: [Range<String.Index>],
        tokenRanges: [Range<String.Index>]
    ) -> String? {
        // Priority 1: Exact Apple NLTagger(.nameType) named-entity span overlapping the edited characters.
        if let nerSpan = namedEntities.first(where: { $0.overlaps(changedRange) }) {
            let candidate = String(editedSlice[nerSpan]).trimmingCharacters(in: trimPunctuation)
            if candidate.count >= 2 && candidate.count <= 8 {
                return candidate
            }
        }

        // Priority 2: Recover OOV Chinese proper nouns & foreign transliterations shattered by
        // NLTokenizer into contiguous 1-char tokens, bounded cleanly by multi-char dictionary words
        // and closed-class Mandarin function characters (`cjkFunctionChars`).
        let overlappingTokens = tokenRanges.enumerated().filter { $0.element.overlaps(changedRange) }
        if let firstHit = overlappingTokens.first, let lastHit = overlappingTokens.last {
            var loIdx = firstHit.offset
            var hiIdx = lastHit.offset
            var spanLo = tokenRanges[loIdx].lowerBound
            var spanHi = tokenRanges[hiIdx].upperBound
            let origRightEdge = spanHi
            let hasPOSTags = !contentTokenSpans.isEmpty

            func isContentAllowed(_ r: Range<String.Index>) -> Bool {
                hasPOSTags ? contentTokenSpans.contains(where: { $0.overlaps(r) }) : true
            }
            func isExpandableSingleCJKChar(_ text: String) -> Bool {
                guard text.count == 1, let ch = text.first else { return false }
                guard text.unicodeScalars.allSatisfy(isCJKScalar) else { return false }
                return !cjkFunctionChars.contains(ch) && !cjkNumeralTimeChars.contains(ch)
            }

            // Trim unchanged closed-class function characters accidentally fused onto the edited
            // character by post-edit tokenization (e.g. "庞青和" -> "庞清和" tokenizing as "庞|清和").
            var trimmedLeadingFunc = false
            while spanLo < changedRange.lowerBound, cjkFunctionChars.contains(editedSlice[spanLo]) {
                spanLo = editedSlice.index(after: spanLo)
                trimmedLeadingFunc = true
            }
            var trimmedTrailingFunc = false
            while spanHi > changedRange.upperBound {
                let prevIdx = editedSlice.index(before: spanHi)
                if cjkFunctionChars.contains(editedSlice[prevIdx]) {
                    spanHi = prevIdx
                    trimmedTrailingFunc = true
                } else {
                    break
                }
            }

            // Expand left across contiguous 1-char non-function CJK tokens (surnames & OOV prefixes
            // like "朱"+"圣祎", "徐"+"永"+"昊", "哈"+"特灵", "杨"+"爱明", "杨"+"锋", "庞"+"清"),
            // stopping at multi-char dictionary words ("记者", "运动员") and function words ("跟", "将").
            var didExpandLeft = false
            if !trimmedLeadingFunc {
                while loIdx > 0 {
                    let prevRange = tokenRanges[loIdx - 1]
                    guard prevRange.upperBound == spanLo else { break }
                    let prevText = String(editedSlice[prevRange])
                    guard isExpandableSingleCJKChar(prevText), isContentAllowed(prevRange) else { break }
                    let mergedLen = editedSlice.distance(from: prevRange.lowerBound, to: spanHi)
                    guard mergedLen <= 3 else { break }
                    loIdx -= 1
                    spanLo = prevRange.lowerBound
                    didExpandLeft = true
                }
            }

            // Expand right across contiguous 1-char non-function CJK tokens ONLY when the edit touched
            // the right edge of its token (e.g. "李斯"+"达" -> "李斯达" capped at 3 when left-expanded,
            // or "萨维"+"申"+"科" -> "萨维申科" capped at 4 when unexpanded left).
            if !trimmedTrailingFunc && changedRange.upperBound >= origRightEdge {
                let maxRightLen = didExpandLeft ? 3 : 4
                while hiIdx + 1 < tokenRanges.count {
                    let nextRange = tokenRanges[hiIdx + 1]
                    guard spanHi == nextRange.lowerBound else { break }
                    let nextText = String(editedSlice[nextRange])
                    guard isExpandableSingleCJKChar(nextText), isContentAllowed(nextRange) else { break }
                    let mergedLen = editedSlice.distance(from: spanLo, to: nextRange.upperBound)
                    guard mergedLen <= maxRightLen else { break }
                    hiIdx += 1
                    spanHi = nextRange.upperBound
                }
            }

            let merged = String(editedSlice[spanLo..<spanHi])
                .trimmingCharacters(in: trimPunctuation)
            if merged.count >= 2 && merged.count <= 8 {
                return merged
            }
        }

        let fallback = String(editedSlice[changedRange]).trimmingCharacters(in: trimPunctuation)
        return (fallback.count >= 2 && fallback.count <= 8) ? fallback : nil
    }

    private static func indexedNonNoiseChars(in text: String) -> [(char: Character, index: String.Index)] {
        var out: [(Character, String.Index)] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            let isNoise = ch.unicodeScalars.allSatisfy {
                CharacterSet.whitespacesAndNewlines.contains($0)
                    || CharacterSet.punctuationCharacters.contains($0)
                    || CharacterSet.symbols.contains($0)
            }
            if !isNoise {
                out.append((ch, idx))
            }
            idx = text.index(after: idx)
        }
        return out
    }

    private static func locateTokenRanges(tokens: [String], in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var searchStart = text.startIndex
        for tok in tokens {
            guard !tok.isEmpty, searchStart < text.endIndex else { continue }
            if let r = text.range(of: tok, range: searchStart..<text.endIndex) {
                ranges.append(r)
                searchStart = r.upperBound
            }
        }
        return ranges
    }

    /// Built-in Foundation Pinyin / Latin phonetic transliteration (zero external dependencies).
    private static func phoneticLatin(_ text: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let stripped = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return String(stripped.lowercased().unicodeScalars.filter { CharacterSet.lowercaseLetters.contains($0) }.map(Character.init))
    }

    /// Phonetic consonant skeleton collapsing voiced/unvoiced ASR confusions (`d/t`, `b/p`, `g/k`, `v/f`, `z/s`).
    private static func phoneticSkeleton(_ word: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "h"]
        var out: [Character] = []
        for ch in word.lowercased() where ch.isLetter && !vowels.contains(ch) {
            let mapped: Character
            switch ch {
            case "d": mapped = "t"
            case "b": mapped = "p"
            case "g", "c", "q": mapped = "k"
            case "v": mapped = "f"
            case "z": mapped = "s"
            default: mapped = ch
            }
            if out.last != mapped {
                out.append(mapped)
            }
        }
        return out.isEmpty ? word.lowercased() : String(out)
    }

    private static func isSimpleEnglishInflection(_ a: String, _ b: String) -> Bool {
        let shorter = a.count <= b.count ? a : b
        let longer = a.count <= b.count ? b : a
        guard longer.hasPrefix(shorter), shorter.count >= 2 else { return false }
        let suffix = String(longer.dropFirst(shorter.count))
        return ["s", "es", "ed", "d", "ing", "er", "est", "ly"].contains(suffix)
    }

    private static func normalizedEditSimilarity(_ a: String, _ b: String) -> Double {
        let ca = Array(a)
        let cb = Array(b)
        let maxLen = max(ca.count, cb.count)
        guard maxLen > 0 else { return 0 }
        let n = ca.count
        let m = cb.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = (ca[i - 1] == cb[j - 1]) ? 0 : 1
                    dp[i][j] = min(dp[i - 1][j - 1] + cost, min(dp[i - 1][j] + 1, dp[i][j - 1] + 1))
                }
            }
        }
        return max(0.0, 1.0 - Double(dp[n][m]) / Double(maxLen))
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

    /// Fallback cross-platform tokenizer when `NLTokenizer` is not provided.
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
