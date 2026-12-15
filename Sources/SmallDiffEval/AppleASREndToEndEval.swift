import Foundation
import SmallDiffCore
#if canImport(Speech) && canImport(AVFoundation)
@preconcurrency import AVFoundation
import Speech
#endif

/// Native Swift FULL CLOSED-LOOP real-audio end-to-end ASR & personalization evaluation suite.
///
/// Designed to empirically decide architecture rather than assuming heuristics work:
///   Trial 1 — Engine Architecture: Apple `DictationTranscriber` vs `SpeechTranscriber` on the EXACT same real speech.
///   Trial 2 — Biasing Budget Sweep: `K = 0` vs `10` vs `30` vs `100` vs `Oracle` (tests dilution & U-WER/U-CER side effects).
///   Trial 3 — `PostDictationEditLearner` Precision vs Recall: real cold-start ASR edit recall + 20 adversarial non-entity
///             edits (10 ZH + 10 EN) measuring false-positive vocabulary pollution rate.
///   Trial 4 — Full Closed-Loop User Journey on real paired audio (AISHELL-1 `zh-CN` + LibriSpeech `test-other` `en-US`):
///             Cold Start (Clip #1) -> User Edit -> Production `PostDictationEditLearner` (`NLTokenizer`)
///             -> Production `AdaptiveVocabularyStore` (20k) -> 2h Chrome/Safari Churn -> Re-Verify Brand-New Clip #2.
enum AppleASREndToEndEval {
    // MARK: - Schemas

    private struct AudioClip: Decodable {
        let id: String
        let referenceText: String
        let audioFile: String
        let durationSeconds: Double
    }

    private struct ClosedLoopPair: Decodable {
        let pairID: String
        let dataset: String
        let locale: String
        let appBundleID: String
        let topicKeys: [String]
        let targetEntity: String
        let coldClip: AudioClip
        let reverifyClip: AudioClip
    }

    private struct DistractorCatalog: Decodable {
        let terms: [String]
    }

    private enum Stage4Condition: String, CaseIterable {
        case coldNoLearn = "A. Dictation Cold (0)"
        case learnedLRU100 = "B. Dictation LRU@100"
        case learnedProd10 = "C1. Dictation Prod@10"
        case learnedProd30 = "C2. Dictation Prod@30"
        case learnedProd100 = "C3. Dictation Prod@100"
        case oracleOnly = "D. Dictation Oracle(1)"
        case speechTranscriberCold = "E1. SpeechTranscriber(0)"
        case speechTranscriberOracle = "E2. SpeechTranscriber(O)"
    }

    private struct MetricsAcc {
        var utterances: Int = 0
        var emptyTranscripts: Int = 0
        var vocabTargetHits: Int = 0
        var entityRecognized: Int = 0

        var overallEdits: Int = 0
        var overallRefLen: Int = 0
        var biasedEdits: Int = 0
        var biasedRefLen: Int = 0
        var unbiasedEdits: Int = 0
        var unbiasedRefLen: Int = 0

        var totalLatencyMs: Double = 0
        var totalAudioSec: Double = 0

        var vocabHitRate: Double { utterances > 0 ? Double(vocabTargetHits) / Double(utterances) : 0 }
        var entityRecall: Double { utterances > 0 ? Double(entityRecognized) / Double(utterances) : 0 }
        var overallErrorRate: Double { overallRefLen > 0 ? Double(overallEdits) / Double(overallRefLen) : 0 }
        var biasedErrorRate: Double { biasedRefLen > 0 ? Double(biasedEdits) / Double(biasedRefLen) : 0 }
        var unbiasedErrorRate: Double { unbiasedRefLen > 0 ? Double(unbiasedEdits) / Double(unbiasedRefLen) : 0 }
        var meanLatencyMs: Double { utterances > 0 ? totalLatencyMs / Double(utterances) : 0 }
        var rtf: Double { totalAudioSec > 0 ? (totalLatencyMs / 1000.0) / totalAudioSec : 0 }
    }

    // MARK: - Deterministic PRNG

    private struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed }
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
            var chosen = Set<Int>()
            var out: [T] = []
            out.reserveCapacity(n)
            while out.count < n {
                let idx = nextInt(in: 0...(array.count - 1))
                if chosen.insert(idx).inserted { out.append(array[idx]) }
            }
            return out
        }
    }

    // MARK: - Entrypoint

    static func run(
        asrDatasetDir: String,
        distractorsPath: String,
        limit: Int? = nil
    ) async throws {
        #if canImport(Speech) && canImport(AVFoundation) && canImport(NaturalLanguage)
        guard #available(macOS 26.0, *) else {
            fputs("ERROR: Apple SpeechAnalyzer closed-loop ASR eval requires macOS 26.0+.\n", stderr)
            exit(1)
        }
        try await runOnMacOS26(
            asrDatasetDir: asrDatasetDir,
            distractorsPath: distractorsPath,
            limit: limit
        )
        #else
        fputs("ERROR: Apple Speech / NaturalLanguage frameworks unavailable on this platform.\n", stderr)
        exit(1)
        #endif
    }

    #if canImport(Speech) && canImport(AVFoundation) && canImport(NaturalLanguage)
    @available(macOS 26.0, *)
    private static func runOnMacOS26(
        asrDatasetDir: String,
        distractorsPath: String,
        limit: Int?
    ) async throws {
        let totalStart = Date()
        let dirURL = URL(fileURLWithPath: asrDatasetDir)
        let manifestURL = dirURL.appendingPathComponent("paired_closed_loop_manifest.jsonl")
        let allPairs = try loadJSONL(ClosedLoopPair.self, url: manifestURL)
        let distractorsData = try Data(contentsOf: URL(fileURLWithPath: distractorsPath))
        let distractors = try JSONDecoder().decode(DistractorCatalog.self, from: distractorsData).terms

        let zhAll = allPairs.filter { $0.locale.hasPrefix("zh") }
        let enAll = allPairs.filter { $0.locale.hasPrefix("en") }
        let zhPairs = limit.map { Array(zhAll.prefix($0)) } ?? zhAll
        let enPairs = limit.map { Array(enAll.prefix($0)) } ?? enAll

        print("SmallDiff Native Swift FULL CLOSED-LOOP End-to-End Apple SpeechAnalyzer Eval")
        print("Experiments : (1) DictationTranscriber vs SpeechTranscriber  (2) Budget K=0/10/30/100/Oracle")
        print("              (3) PostDictationEditLearner Recall + Adversarial Pollution  (4) Closed-Loop Clip1->Clip2")
        print("Dataset dir : \(asrDatasetDir) (\(zhPairs.count) ZH pairs + \(enPairs.count) EN pairs = \((zhPairs.count + enPairs.count) * 2) real WAVs)")
        print("Distractors : \(distractors.count) terms from \(distractorsPath)")

        // Run Trial 3A: Adversarial Non-Entity Pollution Benchmark (always runs, fast & deterministic!)
        runAdversarialEditPollutionBenchmark()

        // Pre-flight Apple SpeechAnalyzer asset availability for BOTH DictationTranscriber and SpeechTranscriber
        let dictSupported = await DictationTranscriber.supportedLocales
        let dictInstalledBefore = await DictationTranscriber.installedLocales
        let speechAvailable = SpeechTranscriber.isAvailable
        let speechSupported = speechAvailable ? await SpeechTranscriber.supportedLocales : []
        print("\n[Preflight] DictationTranscriber: supported=\(dictSupported.count), installed(before)=\(dictInstalledBefore.count)")
        print("[Preflight] SpeechTranscriber   : isAvailable=\(speechAvailable), supported=\(speechSupported.count)")

        var dictLocales = Set<String>()
        var speechLocales = Set<String>()

        for localeID in ["zh-CN", "en-US"] {
            let requested = Locale(identifier: localeID)
            if let resolved = await DictationTranscriber.supportedLocale(equivalentTo: requested) {
                let transcriber = DictationTranscriber(locale: resolved, preset: .progressiveLongDictation)
                let beforeStatus = await AssetInventory.status(forModules: [transcriber])
                print("[Preflight] DictationTranscriber \(localeID) -> \(resolved.identifier), status(before)=\(beforeStatus)")
                do {
                    if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        let dlStart = Date()
                        print("[Preflight] Downloading DictationTranscriber asset for \(resolved.identifier)...")
                        try await installReq.downloadAndInstall()
                        print("[Preflight] Installed DictationTranscriber \(resolved.identifier) in \(String(format: "%.2f", Date().timeIntervalSince(dlStart)))s")
                    }
                    let afterStatus = await AssetInventory.status(forModules: [transcriber])
                    print("[Preflight] DictationTranscriber \(localeID) status(after)=\(afterStatus)")
                    if afterStatus == .installed {
                        dictLocales.insert(localeID)
                    }
                } catch {
                    print("[Preflight] DictationTranscriber \(localeID) install error: \(error)")
                }
            } else {
                print("[Preflight] DictationTranscriber \(localeID): UNSUPPORTED")
            }

            if speechAvailable, let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: requested) {
                let st = SpeechTranscriber(locale: resolved, preset: .transcription)
                let beforeStatus = await AssetInventory.status(forModules: [st])
                print("[Preflight] SpeechTranscriber \(localeID) -> \(resolved.identifier), status(before)=\(beforeStatus)")
                do {
                    if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [st]) {
                        let dlStart = Date()
                        print("[Preflight] Downloading SpeechTranscriber asset for \(resolved.identifier)...")
                        try await installReq.downloadAndInstall()
                        print("[Preflight] Installed SpeechTranscriber \(resolved.identifier) in \(String(format: "%.2f", Date().timeIntervalSince(dlStart)))s")
                    }
                    let afterStatus = await AssetInventory.status(forModules: [st])
                    print("[Preflight] SpeechTranscriber \(localeID) status(after)=\(afterStatus)")
                    if afterStatus == .installed {
                        speechLocales.insert(localeID)
                    }
                } catch {
                    print("[Preflight] SpeechTranscriber \(localeID) install error: \(error)")
                }
            }
        }

        guard !dictLocales.isEmpty || !speechLocales.isEmpty else {
            fputs("ERROR: No Apple SpeechAnalyzer assets could be installed/verified on this host.\n", stderr)
            exit(1)
        }

        if dictLocales.contains("zh-CN"), !zhPairs.isEmpty {
            try await evaluateClosedLoopTrack(
                label: "Track A (Chinese zh-CN): AISHELL-1 Paired Closed-Loop + Engine/Budget Ablation",
                pairs: zhPairs,
                dirURL: dirURL,
                distractors: distractors,
                isChinese: true,
                speechTranscriberReady: speechLocales.contains("zh-CN"),
                seed: 202601
            )
        }

        if dictLocales.contains("en-US"), !enPairs.isEmpty {
            try await evaluateClosedLoopTrack(
                label: "Track B (English en-US): LibriSpeech test-other Paired Closed-Loop + Engine/Budget Ablation",
                pairs: enPairs,
                dirURL: dirURL,
                distractors: distractors,
                isChinese: false,
                speechTranscriberReady: speechLocales.contains("en-US"),
                seed: 202602
            )
        }

        let elapsed = Date().timeIntervalSince(totalStart)
        print("\nCompleted FULL CLOSED-LOOP Apple SpeechAnalyzer end-to-end eval in \(String(format: "%.2f", elapsed))s.")
    }

    // MARK: - Trial 3A: Adversarial Anti-Pollution Benchmark for PostDictationEditLearner

    @available(macOS 26.0, *)
    private static func runAdversarialEditPollutionBenchmark() {
        // 20 realistic NON-entity user edits that MUST NOT pollute the personal vocabulary!
        let negativeCases: [(label: String, inserted: String, edited: String)] = [
            // Chinese everyday prose rewrites, synonym changes, grammar tweaks, punctuation, numbers
            ("ZH synonym rewrite", "我觉得这个方案挺好的", "我觉得这个方案非常不错"),
            ("ZH verb change", "明天我们一起讨论一下", "明天我们一起确认一下"),
            ("ZH time edit", "大概下午三点左右发给你", "大概下午四点半左右发给你"),
            ("ZH punctuation/tone", "好的没问题我马上处理", "好的，没问题，我马上处理。"),
            ("ZH politeness", "请帮我看一下这个文档", "麻烦帮我核对一下这份文档"),
            ("ZH negation flip", "这个功能目前还不需要上线", "这个功能目前已经可以上线"),
            ("ZH casual rewrite", "今天晚上有点忙可能去不了", "今晚临时有事大概率去不了"),
            ("ZH number edit", "一共花了三百五十块钱", "一共花了四百八十块钱"),
            ("ZH clipboard paste", "明天开会记得带电脑", "这是一段从浏览器直接粘贴过来的完全不相关的新段落内容"),
            ("ZH secret paste", "请用测试密钥登录", "请用AIzaSyFakeSecretKey987654321登录"),
            // English everyday prose rewrites, grammar fixes, synonyms, numbers, secrets
            ("EN synonym rewrite", "I think this design is really good", "I think this design is super clean"),
            ("EN verb tweak", "We should send the email tomorrow", "We should ship the update tomorrow"),
            ("EN grammar fix", "He go to the office every morning", "He goes to the office every morning"),
            ("EN tense fix", "I have finish the report already", "I have finished the report already"),
            ("EN time edit", "Let us meet at three pm today", "Let us meet at four pm today"),
            ("EN punctuation", "sounds great thanks for checking", "Sounds great, thanks for checking!"),
            ("EN filler removal", "actually I kind of want to wait", "actually I prefer to wait"),
            ("EN number edit", "the total budget is fifty dollars", "the total budget is eighty dollars"),
            ("EN unrelated paste", "Hello team let us sync tomorrow morning", "Completely different paragraph pasted from browser clipboard"),
            ("EN secret paste", "Set the token to placeholder now", "Set the token to sk-live-secret9988776655 now"),
        ]

        print("\n" + String(repeating: "=", count: 112))
        print("TRIAL 3A: PostDictationEditLearner Adversarial Anti-Pollution Test (20 Non-Entity User Edits, REAL NLTokenizer)")
        print(String(repeating: "-", count: 112))

        var pollutedCases = 0
        var totalPollutedTerms = 0
        var zhPolluted = 0
        var enPolluted = 0

        for tc in negativeCases {
            let extracted = PostDictationEditLearner.extractCorrectedTerms(
                insertedText: tc.inserted,
                updatedFieldText: tc.edited,
                tokenize: AppleNaturalLanguageVocabulary.tokenizeWords
            )
            if !extracted.isEmpty {
                pollutedCases += 1
                totalPollutedTerms += extracted.count
                if tc.label.hasPrefix("ZH") { zhPolluted += 1 } else { enPolluted += 1 }
                print("  [POLLUTION!] \(tc.label): extracted=\(extracted)  ('\(tc.inserted)' -> '\(tc.edited)')")
            }
        }
        let fpRate = Double(pollutedCases) / Double(negativeCases.count) * 100.0
        print("Result: False-Positive Pollution = \(pollutedCases)/\(negativeCases.count) (\(String(format: "%.1f%%", fpRate))) | ZH=\(zhPolluted)/10, EN=\(enPolluted)/10 | Total junk terms leaked=\(totalPollutedTerms)")
    }

    // MARK: - Closed-Loop Track (Trials 1, 2, 3B, 4)

    @available(macOS 26.0, *)
    private static func evaluateClosedLoopTrack(
        label: String,
        pairs: [ClosedLoopPair],
        dirURL: URL,
        distractors: [String],
        isChinese: Bool,
        speechTranscriberReady: Bool,
        seed: UInt64
    ) async throws {
        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let apps = Array(Set(pairs.map(\.appBundleID))).sorted() + ["com.google.Chrome", "com.apple.Safari"]
        let topics = Array(Set(pairs.flatMap(\.topicKeys))).sorted() + (0..<40).map { "old_topic_\($0)" }

        let store = makeSeededStore(
            distractors: distractors,
            apps: apps,
            topics: topics,
            baseTime: baseTime,
            targetSize: 19_500,
            seed: seed + 17
        )

        let churnPool = Array(distractors[22_500..<29_500])
        var churnCursor = 0
        var now = baseTime
        let appleConfig = VoiceServicePreset.appleOnDeviceOffline.config(preserving: .macOSDefault)

        let activeConditions: [Stage4Condition] = speechTranscriberReady
            ? Stage4Condition.allCases
            : Stage4Condition.allCases.filter { $0 != .speechTranscriberCold && $0 != .speechTranscriberOracle }

        var coldClip1Total = 0
        var coldClip1Recognized = 0
        var coldClip1Missed = 0
        var editLearnerAttempted = 0
        var editLearnerExactTargetExtracted = 0
        var editLearnerAnyTermExtracted = 0

        var allClip2Metrics = Dictionary(uniqueKeysWithValues: activeConditions.map { ($0, MetricsAcc()) })
        var missedOnlyClip2Metrics = Dictionary(uniqueKeysWithValues: activeConditions.map { ($0, MetricsAcc()) })
        var clip1ColdAcc = MetricsAcc()
        var clip1PostLearnAcc = MetricsAcc()
        var journeyLogs: [String] = []

        print("\n" + String(repeating: "=", count: 112))
        print(label)
        print(String(repeating: "-", count: 112))

        for (idx, pair) in pairs.enumerated() {
            let target = pair.targetEntity
            let coldContext = VocabularyContext(
                appBundleID: pair.appBundleID,
                topicKeys: pair.topicKeys,
                liveTerms: []
            )

            // STAGE 1: COLD START on Real Audio Clip #1 (entity NOT in 20k store)
            now = now.addingTimeInterval(3_600)
            let coldVocab100 = store.rankTerms(for: coldContext, limit: 100, now: now)
            let pcm1 = try loadPCM16FromWAV(url: dirURL.appendingPathComponent(pair.coldClip.audioFile))
            let (coldHyp1, coldMs1, coldEmpty1) = try await runDictationTranscriber(
                pcmData: pcm1,
                durationSeconds: pair.coldClip.durationSeconds,
                locale: pair.locale,
                config: appleConfig,
                contextTerms: coldVocab100
            )
            let coldScore1 = scoreUtterance(
                reference: pair.coldClip.referenceText,
                hypothesis: coldHyp1,
                target: target,
                isChinese: isChinese
            )
            recordMetrics(
                acc: &clip1ColdAcc,
                score: coldScore1,
                vocabHit: coldVocab100.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame }),
                latencyMs: coldMs1,
                audioSec: pair.coldClip.durationSeconds,
                wasEmpty: coldEmpty1
            )

            coldClip1Total += 1
            let coldMissed = !coldScore1.recognizedTarget
            if coldMissed { coldClip1Missed += 1 } else { coldClip1Recognized += 1 }

            // STAGE 2: USER CORRECTION -> PRODUCTION PostDictationEditLearner (REAL NLTokenizer) -> AdaptiveVocabularyStore
            var correctedText1 = coldHyp1
            var learnedTerms: [String] = []
            if coldMissed {
                editLearnerAttempted += 1
                correctedText1 = simulateMinimalUserEdit(
                    reference: pair.coldClip.referenceText,
                    coldHypothesis: coldHyp1,
                    targetEntity: target,
                    isChinese: isChinese
                )
                learnedTerms = PostDictationEditLearner.extractCorrectedTerms(
                    insertedText: coldHyp1,
                    updatedFieldText: correctedText1,
                    tokenize: AppleNaturalLanguageVocabulary.tokenizeWords
                )
                if !learnedTerms.isEmpty {
                    editLearnerAnyTermExtracted += 1
                    store.record(
                        terms: learnedTerms,
                        source: .userCorrection,
                        appBundleID: pair.appBundleID,
                        topicKeys: pair.topicKeys,
                        now: now.addingTimeInterval(5)
                    )
                }
                if learnedTerms.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) {
                    editLearnerExactTargetExtracted += 1
                }
            }

            // STAGE 3: 2 HOURS OF CROSS-APP CHROME/SAFARI BROWSING CHURN (130 terms)
            let churn1 = (0..<65).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + 65) % churnPool.count
            let churn2 = (0..<65).map { churnPool[(churnCursor + $0) % churnPool.count] }
            churnCursor = (churnCursor + 65) % churnPool.count
            store.record(terms: churn1, source: .windowContext, appBundleID: "com.google.Chrome", topicKeys: ["web_\(idx)"], now: now.addingTimeInterval(2_400))
            store.record(terms: churn2, source: .windowContext, appBundleID: "com.apple.Safari", topicKeys: ["news_\(idx)"], now: now.addingTimeInterval(5_400))

            // STAGE 4: RE-VERIFICATION ON BRAND-NEW REAL AUDIO CLIP #2 ACROSS ALL CONDITIONS
            now = now.addingTimeInterval(7_200)
            let reverifyCtx = VocabularyContext(
                appBundleID: pair.appBundleID,
                topicKeys: pair.topicKeys,
                liveTerms: []
            )
            let lruTop100 = rankLiveLRU(store: store, context: reverifyCtx, limit: 100, now: now)
            let prodTop100 = store.rankTerms(for: reverifyCtx, limit: 100, now: now)
            let prodTop30 = Array(prodTop100.prefix(30))
            let prodTop10 = Array(prodTop100.prefix(10))

            let pcm2 = try loadPCM16FromWAV(url: dirURL.appendingPathComponent(pair.reverifyClip.audioFile))
            var hyp2ByCond: [Stage4Condition: String] = [:]
            var hit2ByCond: [Stage4Condition: Bool] = [:]

            for cond in activeConditions {
                let vocabList: [String]
                let hyp2: String
                let ms2: Double
                let empty2: Bool

                switch cond {
                case .coldNoLearn:
                    vocabList = []
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: [])
                case .learnedLRU100:
                    vocabList = lruTop100
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: vocabList)
                case .learnedProd10:
                    vocabList = prodTop10
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: vocabList)
                case .learnedProd30:
                    vocabList = prodTop30
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: vocabList)
                case .learnedProd100:
                    vocabList = prodTop100
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: vocabList)
                case .oracleOnly:
                    vocabList = [target]
                    (hyp2, ms2, empty2) = try await runDictationTranscriber(pcmData: pcm2, durationSeconds: pair.reverifyClip.durationSeconds, locale: pair.locale, config: appleConfig, contextTerms: vocabList)
                case .speechTranscriberCold:
                    vocabList = []
                    (hyp2, ms2, empty2) = try await runSpeechTranscriber(pcmData: pcm2, locale: pair.locale, contextTerms: [])
                case .speechTranscriberOracle:
                    vocabList = [target]
                    (hyp2, ms2, empty2) = try await runSpeechTranscriber(pcmData: pcm2, locale: pair.locale, contextTerms: vocabList)
                }

                let vocabHit = vocabList.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame })
                let score2 = scoreUtterance(reference: pair.reverifyClip.referenceText, hypothesis: hyp2, target: target, isChinese: isChinese)
                hyp2ByCond[cond] = hyp2
                hit2ByCond[cond] = score2.recognizedTarget

                var accAll = allClip2Metrics[cond] ?? MetricsAcc()
                recordMetrics(acc: &accAll, score: score2, vocabHit: vocabHit, latencyMs: ms2, audioSec: pair.reverifyClip.durationSeconds, wasEmpty: empty2)
                allClip2Metrics[cond] = accAll

                if coldMissed {
                    var accMissed = missedOnlyClip2Metrics[cond] ?? MetricsAcc()
                    recordMetrics(acc: &accMissed, score: score2, vocabHit: vocabHit, latencyMs: ms2, audioSec: pair.reverifyClip.durationSeconds, wasEmpty: empty2)
                    missedOnlyClip2Metrics[cond] = accMissed
                }
            }

            // Same-utterance re-verification on Clip #1 post-learning
            let (postHyp1, postMs1, postEmpty1) = try await runDictationTranscriber(
                pcmData: pcm1,
                durationSeconds: pair.coldClip.durationSeconds,
                locale: pair.locale,
                config: appleConfig,
                contextTerms: prodTop100
            )
            let postScore1 = scoreUtterance(reference: pair.coldClip.referenceText, hypothesis: postHyp1, target: target, isChinese: isChinese)
            recordMetrics(
                acc: &clip1PostLearnAcc,
                score: postScore1,
                vocabHit: prodTop100.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame }),
                latencyMs: postMs1,
                audioSec: pair.coldClip.durationSeconds,
                wasEmpty: postEmpty1
            )

            let prodHasTarget = prodTop100.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame })
            let lruHasTarget = lruTop100.contains(where: { $0.caseInsensitiveCompare(target) == .orderedSame })
            let stStr = speechTranscriberReady
                ? ", E1:\(hit2ByCond[.speechTranscriberCold] == true ? "HIT" : "MISS"), E2:\(hit2ByCond[.speechTranscriberOracle] == true ? "HIT" : "MISS")"
                : ""
            journeyLogs.append(
                "  [\(pair.pairID)] target='\(target)' (\(coldMissed ? "COLD-MISS" : "COLD-HIT ")) | EditLearner=\(learnedTerms) | InTop100(LRU:\(lruHasTarget ? "Y" : "N"), Prod:\(prodHasTarget ? "Y" : "N")) | Clip1Post:\(postScore1.recognizedTarget ? "HIT" : "MISS") | Clip2(A:\(hit2ByCond[.coldNoLearn] == true ? "HIT" : "MISS"), B:\(hit2ByCond[.learnedLRU100] == true ? "HIT" : "MISS"), C10:\(hit2ByCond[.learnedProd10] == true ? "HIT" : "MISS"), C30:\(hit2ByCond[.learnedProd30] == true ? "HIT" : "MISS"), C100:\(hit2ByCond[.learnedProd100] == true ? "HIT" : "MISS"), D:\(hit2ByCond[.oracleOnly] == true ? "HIT" : "MISS")\(stStr))\n" +
                "    Clip1 REF   : \(pair.coldClip.referenceText)\n" +
                "    Clip1 COLD  : \(coldHyp1)\n" +
                (coldMissed ? "    Clip1 EDIT  : \(correctedText1)\n    Clip1 POST  : \(postHyp1)\n" : "") +
                "    Clip2 REF   : \(pair.reverifyClip.referenceText)\n" +
                "    Clip2 A(0)  : \(hyp2ByCond[.coldNoLearn] ?? "")\n" +
                "    Clip2 C100  : \(hyp2ByCond[.learnedProd100] ?? "")\n" +
                "    Clip2 D(O)  : \(hyp2ByCond[.oracleOnly] ?? "")" +
                (speechTranscriberReady ? "\n    Clip2 ST(0) : \(hyp2ByCond[.speechTranscriberCold] ?? "")" : "")
            )
        }

        print("[Stage 1 — Cold Start Clip #1]  Recognized=\(coldClip1Recognized)/\(coldClip1Total) (\(String(format: "%.1f%%", Double(coldClip1Recognized) / Double(max(1, coldClip1Total)) * 100))) | Missed=\(coldClip1Missed)/\(coldClip1Total)")
        print("[Stage 2 — Production PostDictationEditLearner]  Attempted=\(editLearnerAttempted) | AnyTerm=\(editLearnerAnyTermExtracted)/\(editLearnerAttempted) | ExactTarget=\(editLearnerExactTargetExtracted)/\(editLearnerAttempted) (\(String(format: "%.1f%%", Double(editLearnerExactTargetExtracted) / Double(max(1, editLearnerAttempted)) * 100)))")

        let errUnit = isChinese ? "CER" : "WER"

        print("\n[Stage 4A — Clip #1 Same-Utterance Before vs After Learning (N=\(coldClip1Total))]")
        printMetricsHeader(errUnit: errUnit)
        printMetricsRow(name: "Clip1 Cold Start", m: clip1ColdAcc)
        printMetricsRow(name: "Clip1 After Learn(Prod)", m: clip1PostLearnAcc)

        print("\n[Stage 4B — Brand-New Clip #2 Generalization: Engine + Budget Sweep (ALL \(pairs.count) pairs, after 2h Churn)]")
        printMetricsHeader(errUnit: errUnit)
        for cond in activeConditions {
            if let m = allClip2Metrics[cond] {
                printMetricsRow(name: cond.rawValue, m: m)
            }
        }

        if coldClip1Missed > 0 {
            print("\n[Stage 4C — Brand-New Clip #2 on COLD-MISSED Hard Entities ONLY (N=\(coldClip1Missed))]")
            printMetricsHeader(errUnit: errUnit)
            for cond in activeConditions {
                if let m = missedOnlyClip2Metrics[cond] {
                    printMetricsRow(name: cond.rawValue, m: m)
                }
            }
        }

        print("\n[Per-Journey Closed-Loop Trace (\(journeyLogs.count) pairs)]")
        for log in journeyLogs {
            print(log)
        }
    }

    // MARK: - Real Apple Speech Engines (Production DictationTranscriber + Comparative SpeechTranscriber)

    @available(macOS 26.0, *)
    private static func runDictationTranscriber(
        pcmData: Data,
        durationSeconds: Double,
        locale: String,
        config: VoiceServiceConfig,
        contextTerms: [String]
    ) async throws -> (text: String, latencyMs: Double, wasEmpty: Bool) {
        let t0 = Date()
        do {
            let request = VoiceDictationRequest(
                config: config,
                apiKey: nil,
                sourceText: nil,
                contextTerms: contextTerms,
                locale: locale
            )
            let session = AppleOnDeviceDictationSession(request: request)
            try await session.start { _ in }
            let chunkBytes = 3_200
            var offset = 0
            while offset < pcmData.count {
                let end = min(offset + chunkBytes, pcmData.count)
                await session.feedPCM16(pcmData.subdata(in: offset..<end))
                offset = end
            }
            let result = try await session.finish(audioDurationSeconds: durationSeconds)
            return (result.text, Date().timeIntervalSince(t0) * 1000.0, false)
        } catch VoiceError.emptyTranscript {
            return ("", Date().timeIntervalSince(t0) * 1000.0, true)
        }
    }

    @available(macOS 26.0, *)
    private static func runSpeechTranscriber(
        pcmData: Data,
        locale: String,
        contextTerms: [String]
    ) async throws -> (text: String, latencyMs: Double, wasEmpty: Bool) {
        let t0 = Date()
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: locale)),
              let pcm16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true) else {
            return ("", Date().timeIntervalSince(t0) * 1000.0, true)
        }
        let transcriber = SpeechTranscriber(locale: resolved, preset: .transcription)
        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: pcm16Format) else {
            return ("", Date().timeIntervalSince(t0) * 1000.0, true)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !contextTerms.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = Array(contextTerms.prefix(100))
            try? await analyzer.setContext(ctx)
        }
        try await analyzer.prepareToAnalyze(in: bestFormat)

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let collector = Task { () -> String in
            var finals: [String] = []
            var volatile = ""
            do {
                for try await result in transcriber.results {
                    let s = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !s.isEmpty else { continue }
                    if result.isFinal {
                        finals.append(s)
                        volatile = ""
                    } else {
                        volatile = s
                    }
                }
            } catch {}
            if !volatile.isEmpty { finals.append(volatile) }
            let sep = locale.hasPrefix("zh") ? "" : " "
            return finals.joined(separator: sep)
        }

        try await analyzer.start(inputSequence: stream)
        let converter = (bestFormat == pcm16Format) ? nil : AVAudioConverter(from: pcm16Format, to: bestFormat)
        let chunkBytes = 3_200
        var offset = 0
        while offset < pcmData.count {
            let end = min(offset + chunkBytes, pcmData.count)
            let chunk = pcmData.subdata(in: offset..<end)
            offset = end
            if let buf = makeConvertedBuffer(pcmData: chunk, sourceFormat: pcm16Format, targetFormat: bestFormat, converter: converter) {
                continuation.yield(AnalyzerInput(buffer: buf))
            }
        }
        continuation.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        let text = await collector.value
        return (text, Date().timeIntervalSince(t0) * 1000.0, text.isEmpty)
    }

    @available(macOS 26.0, *)
    private static func makeConvertedBuffer(
        pcmData: Data,
        sourceFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter?
    ) -> AVAudioPCMBuffer? {
        let frameCount = pcmData.count / MemoryLayout<Int16>.size
        guard frameCount > 0,
              let raw = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let dst = raw.int16ChannelData?[0] else { return nil }
        raw.frameLength = AVAudioFrameCount(frameCount)
        pcmData.withUnsafeBytes { bytes in
            let ptr = bytes.bindMemory(to: UInt8.self)
            for i in 0..<frameCount {
                dst[i] = Int16(bitPattern: UInt16(ptr[i * 2]) | (UInt16(ptr[i * 2 + 1]) << 8))
            }
        }
        guard let converter else { return raw }
        let ratio = targetFormat.sampleRate / max(1.0, sourceFormat.sampleRate)
        let cap = max(64, AVAudioFrameCount(ceil(Double(frameCount) * ratio) + 32))
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else { return nil }
        var consumed = false
        var err: NSError?
        let status = converter.convert(to: out, error: &err) { _, outStatus in
            if consumed { outStatus.pointee = .noDataNow; return nil }
            consumed = true
            outStatus.pointee = .haveData
            return raw
        }
        return (status != .error && err == nil && out.frameLength > 0) ? out : nil
    }
    #endif

    // MARK: - Minimal Realistic User Edit Simulation (Alignment-Based In-Place Fix)

    private static func simulateMinimalUserEdit(
        reference: String,
        coldHypothesis: String,
        targetEntity: String,
        isChinese: Bool
    ) -> String {
        let hypTrimmed = coldHypothesis.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hypTrimmed.isEmpty else { return targetEntity }

        if isChinese {
            let refChars = normalizeChineseChars(reference)
            let targetChars = Array(targetEntity)
            guard !targetChars.isEmpty, refChars.count >= targetChars.count else { return hypTrimmed }

            var refStart: Int? = nil
            for i in 0...(refChars.count - targetChars.count) {
                if Array(refChars[i..<(i + targetChars.count)]) == targetChars {
                    refStart = i
                    break
                }
            }
            guard let rStart = refStart else { return hypTrimmed }
            let rEnd = rStart + targetChars.count

            var hypChars: [Character] = []
            var hypIndices: [String.Index] = []
            var idx = hypTrimmed.startIndex
            while idx < hypTrimmed.endIndex {
                let ch = hypTrimmed[idx]
                let isNoise = ch.unicodeScalars.allSatisfy {
                    CharacterSet.whitespacesAndNewlines.contains($0)
                        || CharacterSet.punctuationCharacters.contains($0)
                        || CharacterSet.symbols.contains($0)
                }
                if !isNoise {
                    hypChars.append(ch)
                    hypIndices.append(idx)
                }
                idx = hypTrimmed.index(after: idx)
            }
            guard !hypChars.isEmpty else { return targetEntity }

            let span = alignedHypSpan(
                ref: refChars.map(String.init),
                hyp: hypChars.map(String.init),
                refRange: rStart..<rEnd
            )
            guard span.lowerBound < span.upperBound, span.upperBound <= hypIndices.count else {
                let insertPos = span.lowerBound < hypIndices.count ? hypIndices[span.lowerBound] : hypTrimmed.endIndex
                var out = hypTrimmed
                out.insert(contentsOf: targetEntity, at: insertPos)
                return out
            }
            let strStart = hypIndices[span.lowerBound]
            let strEnd = hypTrimmed.index(after: hypIndices[span.upperBound - 1])
            var out = hypTrimmed
            out.replaceSubrange(strStart..<strEnd, with: targetEntity)
            return out
        } else {
            let refWords = normalizeEnglishWords(reference)
            let targetLower = targetEntity.lowercased()
            guard let rIdx = refWords.firstIndex(of: targetLower) else { return hypTrimmed }

            var hypWords: [String] = []
            var hypRanges: [Range<String.Index>] = []
            var i = hypTrimmed.startIndex
            while i < hypTrimmed.endIndex {
                let isWordChar: (Character) -> Bool = { ch in
                    ch.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "'" }
                }
                while i < hypTrimmed.endIndex && !isWordChar(hypTrimmed[i]) {
                    i = hypTrimmed.index(after: i)
                }
                let start = i
                while i < hypTrimmed.endIndex && isWordChar(hypTrimmed[i]) {
                    i = hypTrimmed.index(after: i)
                }
                if start < i {
                    let tok = String(hypTrimmed[start..<i]).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                    if !tok.isEmpty {
                        hypWords.append(tok)
                        hypRanges.append(start..<i)
                    }
                }
            }
            guard !hypWords.isEmpty else { return targetEntity }

            let span = alignedHypSpan(ref: refWords, hyp: hypWords, refRange: rIdx..<(rIdx + 1))
            guard span.lowerBound < span.upperBound, span.upperBound <= hypRanges.count else {
                let insertPos = span.lowerBound < hypRanges.count ? hypRanges[span.lowerBound].lowerBound : hypTrimmed.endIndex
                var out = hypTrimmed
                out.insert(contentsOf: " \(targetEntity) ", at: insertPos)
                return out
            }
            let strStart = hypRanges[span.lowerBound].lowerBound
            let strEnd = hypRanges[span.upperBound - 1].upperBound
            var out = hypTrimmed
            out.replaceSubrange(strStart..<strEnd, with: targetEntity)
            return out
        }
    }

    private static func alignedHypSpan(ref: [String], hyp: [String], refRange: Range<Int>) -> Range<Int> {
        let n = ref.count
        let m = hyp.count
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }
        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = (ref[i - 1] == hyp[j - 1]) ? 0 : 1
                    dp[i][j] = min(dp[i - 1][j - 1] + cost, min(dp[i - 1][j] + 1, dp[i][j - 1] + 1))
                }
            }
        }
        var ops: [(r: Int?, h: Int?)] = []
        var i = n, j = m
        while i > 0 || j > 0 {
            if i > 0 && j > 0 {
                let cost = (ref[i - 1] == hyp[j - 1]) ? 0 : 1
                if dp[i][j] == dp[i - 1][j - 1] + cost {
                    ops.append((i - 1, j - 1)); i -= 1; j -= 1; continue
                }
            }
            if i > 0 && dp[i][j] == dp[i - 1][j] + 1 {
                ops.append((i - 1, nil)); i -= 1
            } else {
                ops.append((nil, j - 1)); j -= 1
            }
        }
        ops.reverse()
        var firstOp: Int? = nil, lastOp: Int? = nil
        for (idx, op) in ops.enumerated() {
            if let r = op.r, refRange.contains(r) {
                if firstOp == nil { firstOp = idx }
                lastOp = idx
            }
        }
        guard var startOp = firstOp, var endOp = lastOp else { return 0..<0 }
        while startOp > 0 && ops[startOp - 1].r == nil { startOp -= 1 }
        while endOp + 1 < ops.count && ops[endOp + 1].r == nil { endOp += 1 }
        let hypHits = ops[startOp...endOp].compactMap(\.h)
        if let lo = hypHits.min(), let hi = hypHits.max() { return lo..<(hi + 1) }
        let prevHyp = ops[0..<startOp].compactMap(\.h).max().map { $0 + 1 } ?? 0
        return prevHyp..<prevHyp
    }

    // MARK: - Baseline Ranker & Store Seeding

    private static func rankLiveLRU(
        store: AdaptiveVocabularyStore,
        context: VocabularyContext,
        limit: Int,
        now: Date
    ) -> [String] {
        var out: [String] = []
        out.reserveCapacity(limit)
        var seen = Set<String>()
        for term in context.liveTerms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ContextTermExtractor.isSafeVocabularyTerm(trimmed) else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                out.append(trimmed)
                if out.count >= limit { return out }
            }
        }
        let active = store.allEntries(now: now).filter { entry in
            !(entry.source == .windowContext
                && entry.hits <= 1
                && now.timeIntervalSince(entry.lastSeenAt) > AdaptiveVocabularyStore.singleHitRetentionSeconds)
        }.sorted {
            if $0.lastSeenAt != $1.lastSeenAt { return $0.lastSeenAt > $1.lastSeenAt }
            return $0.hits > $1.hits
        }
        for entry in active {
            if seen.insert(entry.term.lowercased()).inserted {
                out.append(entry.term)
                if out.count >= limit { break }
            }
        }
        return out
    }

    private static func makeSeededStore(
        distractors: [String],
        apps: [String],
        topics: [String],
        baseTime: Date,
        targetSize: Int,
        seed: UInt64
    ) -> AdaptiveVocabularyStore {
        var rng = SplitMix64(seed: seed)
        var entries: [AdaptiveVocabEntry] = []
        entries.reserveCapacity(targetSize + 200)
        var seen = Set<String>()
        var idx = 0

        for _ in 0..<150 where idx < distractors.count {
            let w = distractors[idx]; idx += 1
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(w.lowercased()).inserted else { continue }
            let chosenApps = rng.sample(apps, count: min(apps.count, 5))
            let totalH = rng.nextInt(in: 12...40)
            let tLast = baseTime.addingTimeInterval(-rng.nextDouble(in: 0.2...3.0) * 86_400)
            let tFirst = baseTime.addingTimeInterval(-rng.nextDouble(in: 30.0...150.0) * 86_400)
            var appMap: [String: Int] = [:]
            for a in chosenApps { appMap[a] = max(1, totalH / chosenApps.count) }
            entries.append(AdaptiveVocabEntry(
                term: w, source: .windowContext, hits: totalH, correctionHits: 0,
                firstSeenAt: tFirst, lastSeenAt: tLast, recentTimestamps: [tLast],
                appHits: appMap, topicHits: [rng.pick(topics): rng.nextInt(in: 2...6)]
            ))
        }

        for _ in 0..<120 where idx < distractors.count {
            let w = distractors[idx]; idx += 1
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(w.lowercased()).inserted else { continue }
            let tLast = baseTime.addingTimeInterval(-rng.nextDouble(in: 10.0...150.0) * 86_400)
            let hits = rng.nextInt(in: 2...5)
            entries.append(AdaptiveVocabEntry(
                term: w, source: .userCorrection, hits: hits, correctionHits: 1,
                firstSeenAt: tLast.addingTimeInterval(-86_400), lastSeenAt: tLast, recentTimestamps: [tLast],
                appHits: [rng.pick(apps): hits], topicHits: [rng.pick(topics): hits]
            ))
        }

        while entries.count < targetSize && idx < distractors.count {
            let w = distractors[idx]; idx += 1
            guard ContextTermExtractor.isSafeVocabularyTerm(w), seen.insert(w.lowercased()).inserted else { continue }
            let hits = rng.nextDouble() < 0.72 ? 2 : rng.nextInt(in: 3...12)
            let tLast = baseTime.addingTimeInterval(-rng.nextDouble(in: 0.5...90.0) * 86_400)
            entries.append(AdaptiveVocabEntry(
                term: w, source: .windowContext, hits: hits, correctionHits: 0,
                firstSeenAt: tLast.addingTimeInterval(-10 * 86_400), lastSeenAt: tLast, recentTimestamps: [tLast],
                appHits: [rng.pick(apps): hits], topicHits: [rng.pick(topics): hits]
            ))
        }

        return AdaptiveVocabularyStore(initialEntries: entries, maxStoredEntries: 30_000)
    }

    // MARK: - Standard ASR Scoring (WER / CER / B-WER / U-WER / Entity Recall)

    private struct UtteranceScore {
        let recognizedTarget: Bool
        let overallEdits: Int
        let overallRefLen: Int
        let biasedEdits: Int
        let biasedRefLen: Int
        let unbiasedEdits: Int
        let unbiasedRefLen: Int
    }

    private static func recordMetrics(
        acc: inout MetricsAcc,
        score: UtteranceScore,
        vocabHit: Bool,
        latencyMs: Double,
        audioSec: Double,
        wasEmpty: Bool
    ) {
        acc.utterances += 1
        if wasEmpty { acc.emptyTranscripts += 1 }
        if vocabHit { acc.vocabTargetHits += 1 }
        if score.recognizedTarget { acc.entityRecognized += 1 }
        acc.overallEdits += score.overallEdits
        acc.overallRefLen += score.overallRefLen
        acc.biasedEdits += score.biasedEdits
        acc.biasedRefLen += score.biasedRefLen
        acc.unbiasedEdits += score.unbiasedEdits
        acc.unbiasedRefLen += score.unbiasedRefLen
        acc.totalLatencyMs += latencyMs
        acc.totalAudioSec += audioSec
    }

    private static func scoreUtterance(
        reference: String,
        hypothesis: String,
        target: String,
        isChinese: Bool
    ) -> UtteranceScore {
        if isChinese {
            let refChars = normalizeChineseChars(reference)
            let hypChars = normalizeChineseChars(hypothesis)
            let hypFlat = String(hypChars)
            let recognized = hypFlat.contains(target)

            var isTargetPos = [Bool](repeating: false, count: refChars.count)
            let tChars = Array(target)
            if !tChars.isEmpty, tChars.count <= refChars.count {
                for i in 0...(refChars.count - tChars.count) {
                    if Array(refChars[i..<(i + tChars.count)]) == tChars {
                        for j in i..<(i + tChars.count) { isTargetPos[j] = true }
                    }
                }
            }
            let aligned = alignAndSplitErrors(
                ref: refChars.map(String.init),
                hyp: hypChars.map(String.init),
                isBiasedRefIndex: isTargetPos
            )
            return UtteranceScore(
                recognizedTarget: recognized,
                overallEdits: aligned.overallEdits,
                overallRefLen: refChars.count,
                biasedEdits: aligned.biasedEdits,
                biasedRefLen: aligned.biasedRefLen,
                unbiasedEdits: aligned.unbiasedEdits,
                unbiasedRefLen: aligned.unbiasedRefLen
            )
        } else {
            let refWords = normalizeEnglishWords(reference)
            let hypWords = normalizeEnglishWords(hypothesis)
            let targetLower = target.lowercased()
            let recognized = hypWords.contains(targetLower)
            let isTargetPos = refWords.map { $0 == targetLower }
            let aligned = alignAndSplitErrors(ref: refWords, hyp: hypWords, isBiasedRefIndex: isTargetPos)
            return UtteranceScore(
                recognizedTarget: recognized,
                overallEdits: aligned.overallEdits,
                overallRefLen: refWords.count,
                biasedEdits: aligned.biasedEdits,
                biasedRefLen: aligned.biasedRefLen,
                unbiasedEdits: aligned.unbiasedEdits,
                unbiasedRefLen: aligned.unbiasedRefLen
            )
        }
    }

    private static func normalizeEnglishWords(_ text: String) -> [String] {
        let lower = text.lowercased()
        let cleaned = lower.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "'" {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
    }

    private static func normalizeChineseChars(_ text: String) -> [Character] {
        text.unicodeScalars.compactMap { scalar -> Character? in
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.punctuationCharacters.contains(scalar)
                || CharacterSet.symbols.contains(scalar) {
                return nil
            }
            return Character(scalar)
        }
    }

    private static func alignAndSplitErrors(
        ref: [String],
        hyp: [String],
        isBiasedRefIndex: [Bool]
    ) -> (overallEdits: Int, biasedEdits: Int, biasedRefLen: Int, unbiasedEdits: Int, unbiasedRefLen: Int) {
        let n = ref.count
        let m = hyp.count
        let biasedRefLen = isBiasedRefIndex.filter { $0 }.count
        let unbiasedRefLen = n - biasedRefLen

        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i }
        for j in 0...m { dp[0][j] = j }

        if n > 0 && m > 0 {
            for i in 1...n {
                for j in 1...m {
                    let cost = (ref[i - 1] == hyp[j - 1]) ? 0 : 1
                    dp[i][j] = min(dp[i - 1][j - 1] + cost, min(dp[i - 1][j] + 1, dp[i][j - 1] + 1))
                }
            }
        }

        var i = n, j = m
        var biasedEdits = 0, unbiasedEdits = 0
        while i > 0 || j > 0 {
            if i > 0 && j > 0 {
                let cost = (ref[i - 1] == hyp[j - 1]) ? 0 : 1
                if dp[i][j] == dp[i - 1][j - 1] + cost {
                    if cost == 1 {
                        if isBiasedRefIndex[i - 1] { biasedEdits += 1 } else { unbiasedEdits += 1 }
                    }
                    i -= 1; j -= 1; continue
                }
            }
            if i > 0 && dp[i][j] == dp[i - 1][j] + 1 {
                if isBiasedRefIndex[i - 1] { biasedEdits += 1 } else { unbiasedEdits += 1 }
                i -= 1
            } else {
                unbiasedEdits += 1
                j -= 1
            }
        }
        return (dp[n][m], biasedEdits, biasedRefLen, unbiasedEdits, unbiasedRefLen)
    }

    // MARK: - WAV Reader & Formatting

    private static func loadPCM16FromWAV(url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        guard data.count >= 44,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            throw NSError(domain: "AppleASREndToEndEval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid WAV header at \(url.path)"])
        }
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: offset..<(offset + 4)), encoding: .ascii) ?? ""
            let size = data.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                Int(UInt32(littleEndian: $0.load(as: UInt32.self)))
            }
            let payloadStart = offset + 8
            if chunkID == "data" {
                let payloadEnd = min(data.count, payloadStart + size)
                return data.subdata(in: payloadStart..<payloadEnd)
            }
            offset = payloadStart + size + (size % 2)
        }
        throw NSError(domain: "AppleASREndToEndEval", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing data chunk in WAV at \(url.path)"])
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

    private static func printMetricsHeader(errUnit: String) {
        print(
            "\(padRight("Condition", 26)) | \(padLeft("Vocab@K", 8)) | \(padLeft("EntityRec", 9)) | " +
            "\(padLeft("B-\(errUnit)", 7)) | \(padLeft("U-\(errUnit)", 7)) | \(padLeft("All-\(errUnit)", 7)) | " +
            "\(padLeft("ms/utt", 8)) | \(padLeft("RTF", 6))"
        )
        print(String(repeating: "-", count: 102))
    }

    private static func printMetricsRow(name: String, m: MetricsAcc) {
        let row = [
            padRight(name, 26),
            padLeft(String(format: "%.1f%%", m.vocabHitRate * 100), 8),
            padLeft(String(format: "%.1f%%", m.entityRecall * 100), 9),
            padLeft(String(format: "%.2f%%", m.biasedErrorRate * 100), 7),
            padLeft(String(format: "%.2f%%", m.unbiasedErrorRate * 100), 7),
            padLeft(String(format: "%.2f%%", m.overallErrorRate * 100), 7),
            padLeft(String(format: "%.0fms", m.meanLatencyMs), 8),
            padLeft(String(format: "%.3f", m.rtf), 6),
        ].joined(separator: " | ")
        print(row)
    }

    private static func padRight(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    private static func padLeft(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}
