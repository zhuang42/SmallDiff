import Foundation
import SmallDiffCore

/// Native Swift evaluation harness that executes SmallDiff's ACTUAL production
/// `AdaptiveVocabularyStore` implementation directly against the Git-LFS-tracked
/// public contextual-biasing datasets under `Evals/datasets/vocab_personalization/`.
enum VocabPersonalizationEval {
    // MARK: - Dataset Schemas

    private struct DistractorCatalog: Decodable {
        let terms: [String]
    }

    private struct EarningsEntity: Decodable {
        let term: String
        let type: String
    }

    private struct EarningsCallRecord: Decodable {
        let callID: String
        let sector: String
        let company: String
        let topicKeys: [String]
        let slideTerms: [String]
        let turns: [[EarningsEntity]]
    }

    private struct AISHELLSessionRecord: Decodable {
        let speakerID: String
        let topicKey: String
        let utterances: [[String]]
    }

    private struct LibriSpeechChapterRecord: Decodable {
        let speakerID: String
        let chapterID: String
        let utterances: [[String]]
    }

    // MARK: - Deterministic PRNG (SplitMix64)

    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func nextDouble() -> Double {
            Double(nextUInt64() >> 11) * (1.0 / Double(1 << 53))
        }

        mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
            range.lowerBound + (range.upperBound - range.lowerBound) * nextDouble()
        }

        mutating func nextInt(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(nextUInt64() % span)
        }

        mutating func pick<T>(_ array: [T]) -> T {
            array[nextInt(in: 0...(array.count - 1))]
        }

        mutating func sample<T>(_ array: [T], count: Int) -> [T] {
            guard !array.isEmpty, count > 0 else { return [] }
            let n = min(count, array.count)
            var indices = Set<Int>()
            var result: [T] = []
            result.reserveCapacity(n)
            while result.count < n {
                let idx = nextInt(in: 0...(array.count - 1))
                if indices.insert(idx).inserted {
                    result.append(array[idx])
                }
            }
            return result
        }

        mutating func shuffle<T>(_ array: inout [T]) {
            guard array.count > 1 else { return }
            for i in stride(from: array.count - 1, through: 1, by: -1) {
                let j = nextInt(in: 0...i)
                if i != j {
                    array.swapAt(i, j)
                }
            }
        }
    }

    // MARK: - Metrics & Summaries

    private struct MetricAccumulator {
        var r100Sum: Double = 0
        var r1000Sum: Double = 0
        var mrrSum: Double = 0
        var ndcg100Sum: Double = 0
        var totalMs: Double = 0
        var count: Int = 0

        mutating func add(ranked: [String], targets: Set<String>, elapsedMs: Double) {
            guard !targets.isEmpty else { return }
            var pos: [String: Int] = [:]
            pos.reserveCapacity(ranked.count)
            for (idx, term) in ranked.enumerated() {
                let k = term.lowercased()
                if pos[k] == nil {
                    pos[k] = idx + 1
                }
            }

            var hits100 = 0
            var hits1000 = 0
            var bestRank: Int? = nil
            var dcg100: Double = 0
            for t in targets {
                if let r = pos[t] {
                    hits1000 += 1
                    if bestRank == nil || r < bestRank! {
                        bestRank = r
                    }
                    if r <= 100 {
                        hits100 += 1
                        dcg100 += 1.0 / log2(Double(r) + 1.0)
                    }
                }
            }

            let idealK = min(targets.count, 100)
            var idcg100: Double = 0
            for i in 0..<idealK {
                idcg100 += 1.0 / log2(Double(i) + 2.0)
            }

            let denom = Double(targets.count)
            r100Sum += Double(hits100) / denom
            r1000Sum += Double(hits1000) / denom
            mrrSum += bestRank.map { 1.0 / Double($0) } ?? 0
            ndcg100Sum += idcg100 > 0 ? (dcg100 / idcg100) : 0
            totalMs += elapsedMs
            count += 1
        }

        var r100: Double { count > 0 ? r100Sum / Double(count) : 0 }
        var r1000: Double { count > 0 ? r1000Sum / Double(count) : 0 }
        var mrr: Double { count > 0 ? mrrSum / Double(count) : 0 }
        var ndcg100: Double { count > 0 ? ndcg100Sum / Double(count) : 0 }
        var meanMs: Double { count > 0 ? totalMs / Double(count) : 0 }
    }

    private struct TrackResult {
        let label: String
        let vocabSize: Int
        let queries: Int
        let metrics: [String: MetricAccumulator]
    }

    private static let rankerNames = [
        "LFU (Freq)",
        "LRU (Recency)",
        "Live + LRU",
        "Production Swift",
    ]

    private static let earningsEntityWER: [String: Double] = [
        "ABBREVIATION": 0.488, "PERSON": 0.482, "FAC": 0.407, "PRODUCT": 0.405,
        "ORG": 0.359, "ALPHANUMERIC": 0.305, "WORK_OF_ART": 0.272, "LAW": 0.270,
        "GPE": 0.225, "NORP": 0.213, "EVENT": 0.122,
    ]

    // MARK: - Entrypoint

    static func run(datasetDir: String, maxQueriesPerTrack: Int = 100) throws {
        let totalStart = Date()
        let dirURL = URL(fileURLWithPath: datasetDir)

        let distractors = try loadDistractors(dirURL: dirURL)
        let earningsCalls = try loadJSONL(EarningsCallRecord.self, url: dirURL.appendingPathComponent("earnings21_conec_stream.jsonl"))
        let aishellSessions = try loadJSONL(AISHELLSessionRecord.self, url: dirURL.appendingPathComponent("aishell_zh_hotwords_stream.jsonl"))
        let libriChapters = try loadJSONL(LibriSpeechChapterRecord.self, url: dirURL.appendingPathComponent("librispeech_rare_stream.jsonl"))

        print("SmallDiff Native Swift Adaptive Vocabulary Personalization Eval")
        print("Datasets loaded from \(datasetDir):")
        print("  - Earnings-21 + ConEC slides : \(earningsCalls.count) calls")
        print("  - AISHELL-1 Chinese hotwords : \(aishellSessions.count) topic sessions")
        print("  - LibriSpeech rare words     : \(libriChapters.count) chapters")
        print("  - Rare distractor catalog    : \(distractors.count) terms")

        let tracks: [TrackResult] = [
            runEarningsTrack(
                calls: earningsCalls,
                distractors: distractors,
                hideLiveTerms: false,
                useSlides: true,
                maxQueries: maxQueriesPerTrack,
                label: "T1: Earnings-21 + ConEC Real Slides + Daily Churn (N=20k+)"
            ),
            runEarningsTrack(
                calls: earningsCalls,
                distractors: distractors,
                hideLiveTerms: true,
                useSlides: false,
                maxQueries: maxQueriesPerTrack,
                label: "T2: Earnings-21 Empty Composer + Daily Churn (N=20k+)"
            ),
            runAISHELLChineseTrack(
                sessions: aishellSessions,
                distractors: distractors,
                maxQueries: maxQueriesPerTrack,
                label: "T3: AISHELL-1 Chinese Hotwords (SeACo-Paraformer) + Churn (N=20k+)"
            ),
            runLibriSpeechTrack(
                chapters: libriChapters,
                distractors: distractors,
                maxQueries: maxQueriesPerTrack,
                label: "T4: LibriSpeech is21_deep_bias Rare Words + Churn (N=20k+)"
            ),
            runCorrectionBloatStressTrack(
                distractors: distractors,
                trials: 15,
                label: "T5: Stress 4A — 220 Stale Corrections vs Fresh ZH+EN Screen (N=20k)"
            ),
        ]

        for track in tracks {
            printTrack(track)
        }

        // Macro average across the 4 REAL public dataset tracks (T1..T4)
        let realTracks = Array(tracks.prefix(4))
        var realMacro: [String: (r100: Double, r1000: Double, mrr: Double, ndcg: Double, ms: Double)] = [:]
        print("\n" + String(repeating: "=", count: 96))
        print("MACRO AVERAGE ACROSS ALL 4 REAL PUBLIC DATASETS (Earnings-21+ConEC, Empty, AISHELL-1 ZH, LibriSpeech)")
        print(String(repeating: "-", count: 96))
        print("\(padRight("Ranker", 18)) | \(padLeft("Avg R@100", 13)) | \(padLeft("Avg R@1000", 15)) | \(padLeft("Avg MRR", 7)) | \(padLeft("Avg NDCG", 8)) | \(padLeft("Swift ms", 9))")
        print(String(repeating: "-", count: 96))

        for name in rankerNames {
            let n = Double(realTracks.count)
            let r100 = realTracks.reduce(0.0) { $0 + ($1.metrics[name]?.r100 ?? 0) } / n
            let r1000 = realTracks.reduce(0.0) { $0 + ($1.metrics[name]?.r1000 ?? 0) } / n
            let mrr = realTracks.reduce(0.0) { $0 + ($1.metrics[name]?.mrr ?? 0) } / n
            let ndcg = realTracks.reduce(0.0) { $0 + ($1.metrics[name]?.ndcg100 ?? 0) } / n
            let ms = realTracks.reduce(0.0) { $0 + ($1.metrics[name]?.meanMs ?? 0) } / n
            realMacro[name] = (r100, r1000, mrr, ndcg, ms)
            print(formatRow(name: name, r100: r100, r1000: r1000, mrr: mrr, ndcg: ndcg, ms: ms))
        }

        // Controlled Post-Dictation Edit-Learning Experiment (actual Swift AdaptiveVocabularyStore ON vs OFF)
        let editResult = runEditLearningControlledExperiment(sessions: aishellSessions, distractors: distractors)
        print("\n" + String(repeating: "=", count: 96))
        print("CONTROLLED POST-DICTATION EDIT-LEARNING EXPERIMENT (AISHELL-1 ZH, Empty Screen, N=20k, Q=\(editResult.queries))")
        print(String(repeating: "-", count: 96))
        print("\(padRight("Policy", 28)) | \(padLeft("Overall R@100", 13)) | \(padLeft("Overall R@1000", 14)) | \(padLeft("MRR", 7))")
        print(String(repeating: "-", count: 96))
        print(formatEditRow(label: "No Edit Learning (OFF)", m: editResult.off))
        print(formatEditRow(label: "With Edit Learning (ON)", m: editResult.on))

        let elapsed = Date().timeIntervalSince(totalStart)
        print("\nCompleted native Swift vocab personalization eval in \(String(format: "%.2f", elapsed))s.")

        // Hard CI Quality-Gain Gate (proves real quality gain of our production Swift implementation!)
        guard let prod = realMacro["Production Swift"],
              let lru = realMacro["LRU (Recency)"],
              let liveLRU = realMacro["Live + LRU"],
              let stress4A = tracks.last?.metrics["Production Swift"] else {
            fputs("ERROR: Missing benchmark metrics.\n", stderr)
            exit(1)
        }

        var failures: [String] = []
        if prod.r100 < lru.r100 + 0.06 {
            failures.append(String(format: "Production 4-dataset R@100 (%.2f%%) failed to beat LRU (%.2f%%) by >= +6pts", prod.r100 * 100, lru.r100 * 100))
        }
        if prod.r100 < liveLRU.r100 + 0.06 {
            failures.append(String(format: "Production 4-dataset R@100 (%.2f%%) failed to beat Live+LRU (%.2f%%) by >= +6pts", prod.r100 * 100, liveLRU.r100 * 100))
        }
        if prod.r1000 < liveLRU.r1000 + 0.03 {
            failures.append(String(format: "Production 4-dataset R@1000 (%.2f%%) failed to beat Live+LRU (%.2f%%) by >= +3pts", prod.r1000 * 100, liveLRU.r1000 * 100))
        }
        if stress4A.r100 < 0.95 {
            failures.append(String(format: "Stress 4A non-starvation R@100 dropped to %.2f%% (< 95%%)", stress4A.r100 * 100))
        }
        if editResult.on.r100 < editResult.off.r100 + 0.03 {
            failures.append(String(format: "Edit learning ON (%.2f%%) failed to beat OFF (%.2f%%) by >= +3pts", editResult.on.r100 * 100, editResult.off.r100 * 100))
        }
        if prod.ms > 50.0 {
            failures.append(String(format: "Production Swift latency at N=20k+ (%.2fms) exceeded 50ms ceiling", prod.ms))
        }

        if !failures.isEmpty {
            fputs("\nQUALITY GATE FAILED:\n", stderr)
            for msg in failures {
                fputs("  - \(msg)\n", stderr)
            }
            exit(1)
        }
        print(String(
            format: "QUALITY GATE PASSED: 4-Dataset R@100=%.2f%% (+%.2f pts vs Live+LRU, +%.2f pts vs LRU), R@1000=%.2f%% (+%.2f pts vs Live+LRU), Stress4A=%.1f%%, EditLearn=+%.2f pts, MeanLatency=%.2fms",
            prod.r100 * 100,
            (prod.r100 - liveLRU.r100) * 100,
            (prod.r100 - lru.r100) * 100,
            prod.r1000 * 100,
            (prod.r1000 - liveLRU.r1000) * 100,
            stress4A.r100 * 100,
            (editResult.on.r100 - editResult.off.r100) * 100,
            prod.ms
        ))
    }

    // MARK: - Evaluation Helpers

    private static func evaluateQuery(
        store: AdaptiveVocabularyStore,
        context: VocabularyContext,
        targets: Set<String>,
        now: Date,
        metrics: inout [String: MetricAccumulator]
    ) {
        let activeEntries = store.allEntries(now: now).filter { entry in
            !(entry.source == .windowContext
                && entry.hits <= 1
                && now.timeIntervalSince(entry.lastSeenAt) > AdaptiveVocabularyStore.singleHitRetentionSeconds)
        }

        // Baseline 1: LFU
        let tLFU = Date()
        let lfu = activeEntries.sorted {
            if $0.hits != $1.hits { return $0.hits > $1.hits }
            return $0.lastSeenAt > $1.lastSeenAt
        }.prefix(1_000).map(\.term)
        metrics["LFU (Freq)"]?.add(ranked: lfu, targets: targets, elapsedMs: Date().timeIntervalSince(tLFU) * 1000)

        // Baseline 2: LRU
        let tLRU = Date()
        let lruEntries = activeEntries.sorted {
            if $0.lastSeenAt != $1.lastSeenAt { return $0.lastSeenAt > $1.lastSeenAt }
            return $0.hits > $1.hits
        }
        let lru = lruEntries.prefix(1_000).map(\.term)
        metrics["LRU (Recency)"]?.add(ranked: lru, targets: targets, elapsedMs: Date().timeIntervalSince(tLRU) * 1000)

        // Baseline 3: Live + LRU
        let tLiveLRU = Date()
        var liveLRU: [String] = []
        liveLRU.reserveCapacity(1_000)
        var seenLL = Set<String>()
        for term in context.liveTerms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { continue }
            if seenLL.insert(trimmed.lowercased()).inserted {
                liveLRU.append(trimmed)
                if liveLRU.count >= 1_000 { break }
            }
        }
        if liveLRU.count < 1_000 {
            for entry in lruEntries {
                if seenLL.insert(entry.term.lowercased()).inserted {
                    liveLRU.append(entry.term)
                    if liveLRU.count >= 1_000 { break }
                }
            }
        }
        metrics["Live + LRU"]?.add(ranked: liveLRU, targets: targets, elapsedMs: Date().timeIntervalSince(tLiveLRU) * 1000)

        // Production Swift AdaptiveVocabularyStore
        let tProd = Date()
        let prod = store.rankTerms(for: context, limit: 1_000, now: now)
        let prodMs = Date().timeIntervalSince(tProd) * 1000
        metrics["Production Swift"]?.add(ranked: prod, targets: targets, elapsedMs: prodMs)
    }

    private static func makeSeededStore(
        distractors: [String],
        apps: [String],
        topics: [String],
        baseTime: Date,
        targetSize: Int,
        seed: UInt64,
        ubiquitousNoise: Int = 150,
        staleCorrections: Int = 120
    ) -> AdaptiveVocabularyStore {
        var rng = SplitMix64(seed: seed)
        var seeded: [AdaptiveVocabEntry] = []
        seeded.reserveCapacity(targetSize + 500)
        var seen = Set<String>()
        var idx = 0

        // 1. Ubiquitous cross-app noise terms
        for _ in 0..<ubiquitousNoise where idx < distractors.count {
            let w = distractors[idx]; idx += 1
            let k = w.lowercased()
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(k).inserted else { continue }
            let appCount = min(apps.count, rng.nextInt(in: 4...min(8, max(4, apps.count))))
            let chosenApps = rng.sample(apps, count: appCount)
            let totalH = rng.nextInt(in: 12...50)
            let tLast = baseTime.addingTimeInterval(-rng.nextDouble(in: 0.1...3.0) * 86_400)
            let tFirst = baseTime.addingTimeInterval(-rng.nextDouble(in: 30.0...180.0) * 86_400)
            var appMap: [String: Int] = [:]
            for a in chosenApps {
                appMap[a] = max(1, totalH / chosenApps.count)
            }
            let topicMap = [rng.pick(topics): rng.nextInt(in: 2...8)]
            seeded.append(AdaptiveVocabEntry(
                term: w,
                source: .windowContext,
                hits: totalH,
                correctionHits: 0,
                firstSeenAt: tFirst,
                lastSeenAt: tLast,
                recentTimestamps: [tLast.addingTimeInterval(-43_200), tLast.addingTimeInterval(-14_400), tLast],
                appHits: appMap,
                topicHits: topicMap
            ))
        }

        // 2. Historical user corrections from 10..180 days ago
        for _ in 0..<staleCorrections where idx < distractors.count {
            let w = distractors[idx]; idx += 1
            let k = w.lowercased()
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(k).inserted else { continue }
            let app = rng.pick(apps)
            let topic = rng.pick(topics)
            let tLast = baseTime.addingTimeInterval(-rng.nextDouble(in: 10.0...180.0) * 86_400)
            let tFirst = tLast.addingTimeInterval(-rng.nextDouble(in: 0.0...30.0) * 86_400)
            let hits = rng.nextInt(in: 2...5)
            seeded.append(AdaptiveVocabEntry(
                term: w,
                source: .userCorrection,
                hits: hits,
                correctionHits: 1,
                firstSeenAt: tFirst,
                lastSeenAt: tLast,
                recentTimestamps: [tLast],
                appHits: [app: hits],
                topicHits: [topic: hits]
            ))
        }

        // 3. Bulk long-tail rare vocabulary up to targetSize
        while seeded.count < targetSize && idx < distractors.count {
            let w = distractors[idx]; idx += 1
            let k = w.lowercased()
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(k).inserted else { continue }
            let r = rng.nextDouble()
            let hits: Int
            let ageDays: Double
            if r < 0.70 {
                hits = 2; ageDays = rng.nextDouble(in: 1.0...90.0)
            } else if r < 0.92 {
                hits = rng.nextInt(in: 3...10); ageDays = rng.nextDouble(in: 0.5...60.0)
            } else {
                hits = rng.nextInt(in: 11...30); ageDays = rng.nextDouble(in: 0.2...30.0)
            }
            let tLast = baseTime.addingTimeInterval(-ageDays * 86_400)
            let tFirst = tLast.addingTimeInterval(-rng.nextDouble(in: 1.0...90.0) * 86_400)
            let nApps = rng.nextDouble() < 0.70 ? 1 : min(2, apps.count)
            let chosenApps = rng.sample(apps, count: nApps)
            let topic = rng.pick(topics)
            var appMap: [String: Int] = [:]
            for a in chosenApps {
                appMap[a] = max(1, hits / nApps)
            }
            seeded.append(AdaptiveVocabEntry(
                term: w,
                source: .windowContext,
                hits: hits,
                correctionHits: 0,
                firstSeenAt: tFirst,
                lastSeenAt: tLast,
                recentTimestamps: [tLast],
                appHits: appMap,
                topicHits: [topic: hits]
            ))
        }

        return AdaptiveVocabularyStore(initialEntries: seeded, maxStoredEntries: 30_000)
    }

    // MARK: - Tracks

    private static func runEarningsTrack(
        calls: [EarningsCallRecord],
        distractors: [String],
        hideLiveTerms: Bool,
        useSlides: Bool,
        maxQueries: Int,
        label: String
    ) -> TrackResult {
        var rng = SplitMix64(seed: 7)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let sectors = Array(Set(calls.map(\.sector))).sorted() + ["Browser"]
        let topics = Array(Set(calls.flatMap(\.topicKeys))).sorted() + (0..<60).map { "oldproj_\($0)" }

        let store = makeSeededStore(
            distractors: distractors,
            apps: sectors,
            topics: topics,
            baseTime: baseTime,
            targetSize: 18_500,
            seed: 107
        )

        var byCall: [String: [(EarningsCallRecord, [[EarningsEntity]])]] = [:]
        for c in calls {
            var blocks: [(EarningsCallRecord, [[EarningsEntity]])] = []
            var start = 0
            while start < c.turns.count {
                let end = min(start + 8, c.turns.count)
                blocks.append((c, Array(c.turns[start..<end])))
                start += 8
            }
            byCall[c.callID] = blocks
        }
        var callIDs = calls.map(\.callID)
        let maxBlocks = byCall.values.map(\.count).max() ?? 0
        var schedule: [(EarningsCallRecord, [[EarningsEntity]])] = []
        for round in 0..<maxBlocks {
            rng.shuffle(&callIDs)
            for cid in callIDs {
                if let blks = byCall[cid], round < blks.count {
                    schedule.append(blks[round])
                }
            }
        }

        var now = baseTime
        var metrics = Dictionary(uniqueKeysWithValues: rankerNames.map { ($0, MetricAccumulator()) })
        let uiPool = Array(distractors[21_000..<22_500])
        let churnPool = Array(distractors[22_500..<29_500])
        var churnCursor = 0
        var step = 0
        var queries = 0

        for (call, block) in schedule {
            let gap = rng.nextDouble(in: 2.0...8.0) * 3_600
            let churnN = rng.nextInt(in: 25...55)
            let churnWords = (0..<churnN).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + churnN) % churnPool.count
            now = now.addingTimeInterval(gap * 0.5)
            store.record(terms: churnWords, source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now)
            store.record(terms: Array(churnWords.prefix(10)), source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now.addingTimeInterval(60))
            now = now.addingTimeInterval(gap * 0.5)

            var prevEnts: [String] = []
            let slideTerms = useSlides ? Array(call.slideTerms.prefix(25)) : []

            for turn in block {
                now = now.addingTimeInterval(rng.nextDouble(in: 25.0...90.0))
                step += 1
                let safeTargets = Set(turn.map(\.term).filter(ContextTermExtractor.isSafeVocabularyTerm).map { $0.lowercased() })
                let liveTerms: [String] = hideLiveTerms ? [] : (Array(prevEnts.suffix(15)) + slideTerms + rng.sample(uiPool, count: 15))

                if !safeTargets.isEmpty && step > 60 && queries < maxQueries && (step % 6 == 0) {
                    let activeKeys = Set(store.allEntries(now: now).map { $0.term.lowercased() })
                    let liveKeys = Set(liveTerms.map { $0.lowercased() })
                    let retrievable = safeTargets.intersection(activeKeys.union(liveKeys))
                    if !retrievable.isEmpty {
                        queries += 1
                        let ctx = VocabularyContext(appBundleID: call.sector, topicKeys: call.topicKeys, liveTerms: liveTerms)
                        evaluateQuery(store: store, context: ctx, targets: retrievable, now: now, metrics: &metrics)
                    }
                }

                if !turn.isEmpty {
                    let phrases = turn.map(\.term)
                    store.record(terms: phrases, source: .windowContext, appBundleID: call.sector, topicKeys: call.topicKeys, now: now)
                    var corrected: [String] = []
                    for ent in turn {
                        let wer = earningsEntityWER[ent.type] ?? 0.25
                        if rng.nextDouble() < wer * 0.30 {
                            corrected.append(ent.term)
                        }
                    }
                    if !corrected.isEmpty {
                        store.record(terms: corrected, source: .userCorrection, appBundleID: call.sector, topicKeys: call.topicKeys, now: now.addingTimeInterval(5))
                    }
                    prevEnts.append(contentsOf: phrases)
                }
            }
        }

        return TrackResult(label: label, vocabSize: store.count, queries: queries, metrics: metrics)
    }

    private static func runAISHELLChineseTrack(
        sessions: [AISHELLSessionRecord],
        distractors: [String],
        maxQueries: Int,
        label: String
    ) -> TrackResult {
        var rng = SplitMix64(seed: 31)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let apps = Array(Set(sessions.map(\.speakerID))).sorted() + ["Browser"]
        let topics = Array(Set(sessions.map(\.topicKey))).sorted() + (0..<60).map { "old_zh_\($0)" }

        let store = makeSeededStore(
            distractors: distractors,
            apps: apps,
            topics: topics,
            baseTime: baseTime,
            targetSize: 18_500,
            seed: 131
        )

        var bySpk: [String: [(String, String, [[String]])]] = [:]
        for s in sessions {
            var start = 0
            while start < s.utterances.count {
                let end = min(start + 5, s.utterances.count)
                bySpk[s.speakerID, default: []].append((s.speakerID, s.topicKey, Array(s.utterances[start..<end])))
                start += 5
            }
        }
        var spkIDs = Array(bySpk.keys).sorted()
        let maxB = bySpk.values.map(\.count).max() ?? 0
        var schedule: [(String, String, [[String]])] = []
        for r in 0..<maxB {
            rng.shuffle(&spkIDs)
            for sid in spkIDs {
                if let blks = bySpk[sid], r < blks.count {
                    schedule.append(blks[r])
                }
            }
        }

        var now = baseTime
        var metrics = Dictionary(uniqueKeysWithValues: rankerNames.map { ($0, MetricAccumulator()) })
        let uiPool = Array(distractors[21_000..<22_500])
        let churnPool = Array(distractors[22_500..<29_500])
        var churnCursor = 0
        var step = 0
        var queries = 0

        for (spk, topicKey, block) in schedule {
            let gap = rng.nextDouble(in: 1.0...5.0) * 3_600
            let churnN = rng.nextInt(in: 15...35)
            let churnWords = (0..<churnN).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + churnN) % churnPool.count
            now = now.addingTimeInterval(gap * 0.5)
            store.record(terms: churnWords, source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now)
            now = now.addingTimeInterval(gap * 0.5)

            var prevHW: [String] = []
            for targets in block {
                now = now.addingTimeInterval(rng.nextDouble(in: 15.0...60.0))
                step += 1
                let safeTargets = Set(targets.filter(ContextTermExtractor.isSafeVocabularyTerm).map { $0.lowercased() })
                let liveTerms: [String] = (step % 2 == 0) ? (Array(prevHW.suffix(10)) + rng.sample(uiPool, count: 18)) : []

                if !safeTargets.isEmpty && step > 40 && queries < maxQueries && (step % 4 == 0) {
                    let activeKeys = Set(store.allEntries(now: now).map { $0.term.lowercased() })
                    let liveKeys = Set(liveTerms.map { $0.lowercased() })
                    let retrievable = safeTargets.intersection(activeKeys.union(liveKeys))
                    if !retrievable.isEmpty {
                        queries += 1
                        let ctx = VocabularyContext(appBundleID: spk, topicKeys: [topicKey], liveTerms: liveTerms)
                        evaluateQuery(store: store, context: ctx, targets: retrievable, now: now, metrics: &metrics)
                    }
                }

                if !targets.isEmpty {
                    store.record(terms: targets, source: .windowContext, appBundleID: spk, topicKeys: [topicKey], now: now)
                    let corr = targets.filter { _ in rng.nextDouble() < 0.25 }
                    if !corr.isEmpty {
                        store.record(terms: corr, source: .userCorrection, appBundleID: spk, topicKeys: [topicKey], now: now.addingTimeInterval(4))
                    }
                    prevHW.append(contentsOf: targets)
                }
            }
        }

        return TrackResult(label: label, vocabSize: store.count, queries: queries, metrics: metrics)
    }

    private static func runLibriSpeechTrack(
        chapters: [LibriSpeechChapterRecord],
        distractors: [String],
        maxQueries: Int,
        label: String
    ) -> TrackResult {
        var rng = SplitMix64(seed: 19)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let apps = Array(Set(chapters.map(\.speakerID))).sorted() + ["Browser"]
        let topics = Array(Set(chapters.map(\.chapterID))).sorted()

        let store = makeSeededStore(
            distractors: distractors,
            apps: apps,
            topics: topics,
            baseTime: baseTime,
            targetSize: 18_000,
            seed: 119
        )

        var byChap: [Int: [(String, String, [[String]])]] = [:]
        for (i, c) in chapters.enumerated() {
            var start = 0
            while start < c.utterances.count {
                let end = min(start + 6, c.utterances.count)
                byChap[i, default: []].append((c.speakerID, c.chapterID, Array(c.utterances[start..<end])))
                start += 6
            }
        }
        var cids = Array(0..<chapters.count)
        let maxB = byChap.values.map(\.count).max() ?? 0
        var schedule: [(String, String, [[String]])] = []
        for r in 0..<maxB {
            rng.shuffle(&cids)
            for cid in cids {
                if let blks = byChap[cid], r < blks.count {
                    schedule.append(blks[r])
                }
            }
        }

        var now = baseTime
        var metrics = Dictionary(uniqueKeysWithValues: rankerNames.map { ($0, MetricAccumulator()) })
        let uiPool = Array(distractors[21_000..<22_500])
        let churnPool = Array(distractors[22_500..<29_500])
        var churnCursor = 0
        var step = 0
        var queries = 0

        for (spk, chap, block) in schedule {
            let gap = rng.nextDouble(in: 1.0...5.0) * 3_600
            let churnN = rng.nextInt(in: 15...35)
            let churnWords = (0..<churnN).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + churnN) % churnPool.count
            now = now.addingTimeInterval(gap * 0.5)
            store.record(terms: churnWords, source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now)
            now = now.addingTimeInterval(gap * 0.5)

            var prevW: [String] = []
            for targets in block {
                now = now.addingTimeInterval(rng.nextDouble(in: 15.0...60.0))
                step += 1
                let safeTargets = Set(targets.filter(ContextTermExtractor.isSafeVocabularyTerm).map { $0.lowercased() })
                let liveTerms: [String] = (step % 2 == 0) ? (Array(prevW.suffix(10)) + rng.sample(uiPool, count: 18)) : []

                if !safeTargets.isEmpty && step > 60 && queries < maxQueries && (step % 6 == 0) {
                    let activeKeys = Set(store.allEntries(now: now).map { $0.term.lowercased() })
                    let liveKeys = Set(liveTerms.map { $0.lowercased() })
                    let retrievable = safeTargets.intersection(activeKeys.union(liveKeys))
                    if !retrievable.isEmpty {
                        queries += 1
                        let ctx = VocabularyContext(appBundleID: spk, topicKeys: [chap], liveTerms: liveTerms)
                        evaluateQuery(store: store, context: ctx, targets: retrievable, now: now, metrics: &metrics)
                    }
                }

                if !targets.isEmpty {
                    store.record(terms: targets, source: .windowContext, appBundleID: spk, topicKeys: [chap], now: now)
                    let corr = targets.filter { _ in rng.nextDouble() < 0.15 }
                    if !corr.isEmpty {
                        store.record(terms: corr, source: .userCorrection, appBundleID: spk, topicKeys: [chap], now: now.addingTimeInterval(3))
                    }
                    prevW.append(contentsOf: targets)
                }
            }
        }

        return TrackResult(label: label, vocabSize: store.count, queries: queries, metrics: metrics)
    }

    private static func runCorrectionBloatStressTrack(
        distractors: [String],
        trials: Int,
        label: String
    ) -> TrackResult {
        let apps = [
            "com.apple.dt.Xcode", "com.tinyspeck.slackmacgap", "com.tencent.xinWeChat",
            "com.google.Chrome", "com.apple.Safari", "com.microsoft.VSCode",
            "com.apple.mail", "md.obsidian",
        ]
        let topics = (0..<40).map { "proj_\($0)" }
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        var metrics = Dictionary(uniqueKeysWithValues: rankerNames.map { ($0, MetricAccumulator()) })
        let uiPool = Array(distractors[22_000..<23_500])

        for trial in 0..<trials {
            var rng = SplitMix64(seed: UInt64(77 + trial))
            let store = makeSeededStore(
                distractors: distractors,
                apps: apps,
                topics: topics,
                baseTime: now,
                targetSize: 20_000,
                seed: UInt64(77 + trial * 17),
                ubiquitousNoise: 150,
                staleCorrections: 220
            )
            let targets = [
                "蓝舟模块\(trial)", "KuehneSync\(trial)", "SayKeyCore\(trial)",
                "星河引擎\(trial)", "AudioTapV\(trial)", "张明宇\(trial)",
            ]
            var live = targets + rng.sample(uiPool, count: 22)
            rng.shuffle(&live)
            let ctx = VocabularyContext(
                appBundleID: "com.tinyspeck.slackmacgap",
                topicKeys: ["newthread_\(trial)", "launch"],
                liveTerms: live
            )
            evaluateQuery(
                store: store,
                context: ctx,
                targets: Set(targets.map { $0.lowercased() }),
                now: now.addingTimeInterval(60),
                metrics: &metrics
            )
        }

        return TrackResult(label: label, vocabSize: 20_000, queries: trials, metrics: metrics)
    }

    private static func runEditLearningControlledExperiment(
        sessions: [AISHELLSessionRecord],
        distractors: [String]
    ) -> (queries: Int, off: MetricAccumulator, on: MetricAccumulator) {
        var rng = SplitMix64(seed: 55)
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let apps = Array(Set(sessions.map(\.speakerID))).sorted() + ["Browser"]
        let topics = Array(Set(sessions.map(\.topicKey))).sorted()

        let storeOff = makeSeededStore(distractors: distractors, apps: apps, topics: topics, baseTime: baseTime, targetSize: 18_500, seed: 155)
        let storeOn = makeSeededStore(distractors: distractors, apps: apps, topics: topics, baseTime: baseTime, targetSize: 18_500, seed: 155)

        var bySpk: [String: [(String, String, [[String]])]] = [:]
        for s in sessions {
            var start = 0
            while start < s.utterances.count {
                let end = min(start + 5, s.utterances.count)
                bySpk[s.speakerID, default: []].append((s.speakerID, s.topicKey, Array(s.utterances[start..<end])))
                start += 5
            }
        }
        var spkIDs = Array(bySpk.keys).sorted()
        let maxB = bySpk.values.map(\.count).max() ?? 0
        var schedule: [(String, String, [[String]])] = []
        for r in 0..<maxB {
            rng.shuffle(&spkIDs)
            for sid in spkIDs {
                if let blks = bySpk[sid], r < blks.count {
                    schedule.append(blks[r])
                }
            }
        }

        var now = baseTime
        var offAcc = MetricAccumulator()
        var onAcc = MetricAccumulator()
        let churnPool = Array(distractors[22_500..<29_500])
        var churnCursor = 0
        var step = 0
        var queries = 0

        for (spk, topicKey, block) in schedule {
            now = now.addingTimeInterval(rng.nextDouble(in: 1.0...5.0) * 3_600)
            let churnWords = (0..<25).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + 25) % churnPool.count
            storeOff.record(terms: churnWords, source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now)
            storeOn.record(terms: churnWords, source: .windowContext, appBundleID: "Browser", topicKeys: ["web_\(step / 20)"], now: now)

            for targets in block {
                now = now.addingTimeInterval(rng.nextDouble(in: 20.0...60.0))
                step += 1
                let safeTargets = Set(targets.filter(ContextTermExtractor.isSafeVocabularyTerm).map { $0.lowercased() })
                if !safeTargets.isEmpty && step > 40 && queries < 120 && (step % 4 == 0) {
                    queries += 1
                    let ctx = VocabularyContext(appBundleID: spk, topicKeys: [topicKey], liveTerms: [])
                    let rOff = storeOff.rankTerms(for: ctx, limit: 1_000, now: now)
                    let rOn = storeOn.rankTerms(for: ctx, limit: 1_000, now: now)
                    offAcc.add(ranked: rOff, targets: safeTargets, elapsedMs: 0)
                    onAcc.add(ranked: rOn, targets: safeTargets, elapsedMs: 0)
                }

                for w in targets {
                    if rng.nextDouble() < 0.40 {
                        storeOff.record(terms: [w], source: .windowContext, appBundleID: spk, topicKeys: [topicKey], now: now)
                        storeOn.record(terms: [w], source: .windowContext, appBundleID: spk, topicKeys: [topicKey], now: now)
                    } else if rng.nextDouble() < 0.35 {
                        // Spoken from memory & misrecognized -> user corrects it after dictation
                        storeOn.record(terms: [w], source: .userCorrection, appBundleID: spk, topicKeys: [topicKey], now: now.addingTimeInterval(4))
                    }
                }
            }
        }

        return (queries, offAcc, onAcc)
    }

    // MARK: - Loaders & Printing

    private static func loadDistractors(dirURL: URL) throws -> [String] {
        let data = try Data(contentsOf: dirURL.appendingPathComponent("rare_distractors_30k.json"))
        let catalog = try JSONDecoder().decode(DistractorCatalog.self, from: data)
        return catalog.terms
    }

    private static func loadJSONL<T: Decodable>(_ type: T.Type, url: URL) throws -> [T] {
        let text = try String(contentsOf: url, encoding: .utf8)
        let decoder = JSONDecoder()
        var out: [T] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            out.append(try decoder.decode(T.self, from: Data(line.utf8)))
        }
        return out
    }

    private static func printTrack(_ track: TrackResult) {
        print("\n" + String(repeating: "=", count: 96))
        print("\(track.label)  (N=\(track.vocabSize), Q=\(track.queries))")
        print(String(repeating: "-", count: 96))
        print("\(padRight("Ranker", 18)) | \(padLeft("R@100 (Apple)", 13)) | \(padLeft("R@1000 (Gemini)", 15)) | \(padLeft("MRR", 7)) | \(padLeft("NDCG@100", 8)) | \(padLeft("Swift ms", 9))")
        print(String(repeating: "-", count: 96))
        for name in rankerNames {
            guard let m = track.metrics[name] else { continue }
            print(formatRow(
                name: name,
                r100: m.r100,
                r1000: m.r1000,
                mrr: m.mrr,
                ndcg: m.ndcg100,
                ms: m.meanMs
            ))
        }
    }

    private static func padRight(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    private static func padLeft(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }

    private static func formatRow(
        name: String,
        r100: Double,
        r1000: Double,
        mrr: Double,
        ndcg: Double,
        ms: Double
    ) -> String {
        let c1 = padRight(name, 18)
        let c2 = padLeft(String(format: "%.2f%%", r100 * 100), 13)
        let c3 = padLeft(String(format: "%.2f%%", r1000 * 100), 15)
        let c4 = padLeft(String(format: "%.4f", mrr), 7)
        let c5 = padLeft(String(format: "%.4f", ndcg), 8)
        let c6 = padLeft(String(format: "%.2fms", ms), 9)
        return "\(c1) | \(c2) | \(c3) | \(c4) | \(c5) | \(c6)"
    }

    private static func formatEditRow(label: String, m: MetricAccumulator) -> String {
        let c1 = padRight(label, 28)
        let c2 = padLeft(String(format: "%.2f%%", m.r100 * 100), 13)
        let c3 = padLeft(String(format: "%.2f%%", m.r1000 * 100), 14)
        let c4 = padLeft(String(format: "%.4f", m.mrr), 7)
        return "\(c1) | \(c2) | \(c3) | \(c4)"
    }
}
