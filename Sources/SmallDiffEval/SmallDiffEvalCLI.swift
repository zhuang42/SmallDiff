import Foundation
import SmallDiffCore

#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, *)
@Generable
private struct EvalAppleRefineDraft {
    @Guide(description: "Complete proofread English text with all grammar, spelling, capitalization, and agreement errors fixed. Copy the input verbatim only when it has zero errors.")
    var revisedText: String
}

@available(macOS 26.0, *)
private final class AppleEvalClient: @unchecked Sendable {
    func refine(selectedText: String, style: RefineStyle) async throws -> RefineOutcome {
        let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
        guard case .available = model.availability else {
            throw RefineError.invalidConfiguration("Apple Intelligence is not ready on this Mac (\(model.availability)).")
        }
        let session = LanguageModelSession(
            model: model,
            instructions: RefinePromptBuilder.appleOnDeviceInstructions(for: style)
        )
        let options = GenerationOptions(sampling: .greedy)
        let response = try await session.respond(
            to: RefinePromptBuilder.userPrompt(for: selectedText),
            generating: EvalAppleRefineDraft.self,
            options: options
        )
        return try RefineResponseParser.buildOutcome(
            looksGood: false,
            revisedText: response.content.revisedText,
            originalText: selectedText
        )
    }
}
#endif

private func normalizeOllamaBaseURL(_ raw: String?) -> String {
    var trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
        return "http://127.0.0.1:11434"
    }
    if !trimmed.contains("://") {
        trimmed = "http://" + trimmed
    }
    if trimmed.hasPrefix("http://0.0.0.0") {
        trimmed = trimmed.replacingOccurrences(of: "http://0.0.0.0", with: "http://127.0.0.1")
    }
    if let url = URL(string: trimmed), url.port == nil, !trimmed.hasSuffix(":11434") {
        trimmed += ":11434"
    }
    while trimmed.hasSuffix("/") {
        trimmed.removeLast()
    }
    return trimmed
}

private enum EvalTarget: Equatable {
    case apple
    case ollama(model: String)
    case openAI(model: String)

    var providerName: String {
        switch self {
        case .apple: return "apple_on_device"
        case .ollama: return "ollama"
        case .openAI: return "openai_compatible"
        }
    }

    var label: String {
        switch self {
        case .apple: return "Apple Intelligence (On-Device)"
        case .ollama(let model): return "ollama/\(model)"
        case .openAI(let model): return "openai/\(model)"
        }
    }

    static func parse(_ raw: String) -> EvalTarget? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "apple" || trimmed == "apple-on-device" {
            return .apple
        }
        if trimmed.hasPrefix("ollama:") {
            let model = String(trimmed.dropFirst("ollama:".count))
            return model.isEmpty ? nil : .ollama(model: model)
        }
        if trimmed.hasPrefix("openai:") {
            let model = String(trimmed.dropFirst("openai:".count))
            return model.isEmpty ? nil : .openAI(model: model)
        }
        return nil
    }
}

private struct CLIOptions {
    var datasetPath: String = "Evals/smalldiff_eval_v1.json"
    var vocabDatasetDir: String = "Evals/datasets/vocab_personalization"
    var vocabEval: Bool = false
    var appleASREval: Bool = false
    var asrDatasetDir: String = "Evals/datasets/asr_audio_eval"
    var targets: [EvalTarget] = []
    var ollamaURL: String = normalizeOllamaBaseURL(ProcessInfo.processInfo.environment["OLLAMA_HOST"])
    var openAIURL: String = ProcessInfo.processInfo.environment["OPENAI_BASE_URL"] ?? "https://api.openai.com/v1"
    var apiKey: String? = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]
    var outputMarkdownPath: String? = nil
    var outputJSONPath: String? = nil
    var limit: Int? = nil
    var dryRun: Bool = false
    var timeoutSeconds: Double = 30
}

private func parseArgs(_ args: [String]) -> CLIOptions {
    var opts = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--dataset":
            if i + 1 < args.count { opts.datasetPath = args[i + 1]; i += 1 }
        case "--dataset-dir":
            if i + 1 < args.count { opts.vocabDatasetDir = args[i + 1]; i += 1 }
        case "--vocab-eval":
            opts.vocabEval = true
        case "--apple-asr-eval":
            opts.appleASREval = true
        case "--asr-dataset-dir":
            if i + 1 < args.count { opts.asrDatasetDir = args[i + 1]; i += 1 }
        case "--target":
            if i + 1 < args.count, let target = EvalTarget.parse(args[i + 1]) {
                opts.targets.append(target)
                i += 1
            } else {
                fputs("Invalid --target value. Use 'apple', 'ollama:<model>', or 'openai:<model>'.\n", stderr)
                exit(2)
            }
        case "--ollama-url":
            if i + 1 < args.count { opts.ollamaURL = normalizeOllamaBaseURL(args[i + 1]); i += 1 }
        case "--openai-url":
            if i + 1 < args.count { opts.openAIURL = args[i + 1]; i += 1 }
        case "--api-key":
            if i + 1 < args.count { opts.apiKey = args[i + 1]; i += 1 }
        case "--output":
            if i + 1 < args.count { opts.outputMarkdownPath = args[i + 1]; i += 1 }
        case "--json-output":
            if i + 1 < args.count { opts.outputJSONPath = args[i + 1]; i += 1 }
        case "--limit":
            if i + 1 < args.count, let n = Int(args[i + 1]), n > 0 { opts.limit = n; i += 1 }
        case "--timeout":
            if i + 1 < args.count, let sec = Double(args[i + 1]), sec > 0 { opts.timeoutSeconds = sec; i += 1 }
        case "--dry-run":
            opts.dryRun = true
        case "--help", "-h":
            printUsage()
            exit(0)
        default:
            fputs("Unknown argument: \(arg)\n", stderr)
            printUsage()
            exit(2)
        }
        i += 1
    }
    return opts
}

private func printUsage() {
    print("""
    SmallDiffEval — Benchmark refinement quality & SayKey adaptive vocabulary personalization.

    Usage:
      swift run SmallDiffEval --dry-run [--dataset Evals/smalldiff_eval_v1.json]
      swift run -c release SmallDiffEval --vocab-eval [--dataset-dir Evals/datasets/vocab_personalization]
      swift run -c release SmallDiffEval --apple-asr-eval [--asr-dataset-dir Evals/datasets/asr_audio_eval]
      swift run SmallDiffEval --target apple --target ollama:gemma4:e4b --output eval_report.md

    Options:
      --vocab-eval           Run native Swift AdaptiveVocabularyStore eval on Git LFS public datasets
      --apple-asr-eval       Run end-to-end real-audio ASR eval via Apple SpeechAnalyzer (DictationTranscriber)
      --asr-dataset-dir <d>  Directory of real-audio ASR eval WAVs + manifest.jsonl
      --dataset-dir <dir>    Directory of vocab personalization datasets (default: Evals/datasets/vocab_personalization)
      --dataset <path>       Path to JSON refine eval dataset (default: Evals/smalldiff_eval_v1.json)
      --target <spec>        Repeatable target: 'apple', 'ollama:<model>', or 'openai:<model>'
      --ollama-url <url>     Ollama base URL (default: http://127.0.0.1:11434)
      --openai-url <url>     OpenAI-compatible base URL (default: https://api.openai.com/v1)
      --api-key <key>        API key for OpenAI-compatible target (or OPENAI_API_KEY env var)
      --output <file.md>     Write Markdown comparison report to path
      --json-output <file>   Write full JSON results to path
      --limit <n>            Run only the first N cases / queries per track
      --timeout <seconds>    Per-request timeout in seconds (default: 30)
      --dry-run              Validate dataset integrity and run synthetic scorer self-check without calling models
    """)
}

@main
struct SmallDiffEvalRunner {
    static func main() async {
        let opts = parseArgs(CommandLine.arguments)

        if opts.vocabEval {
            do {
                try VocabPersonalizationEval.run(
                    datasetDir: opts.vocabDatasetDir,
                    maxQueriesPerTrack: opts.limit ?? 100
                )
            } catch {
                fputs("Vocab personalization eval failed: \(error)\n", stderr)
                exit(1)
            }
            return
        }

        if opts.appleASREval {
            do {
                try await AppleASREndToEndEval.run(
                    asrDatasetDir: opts.asrDatasetDir,
                    distractorsPath: "\(opts.vocabDatasetDir)/rare_distractors_30k.json",
                    limit: opts.limit
                )
            } catch {
                fputs("Apple SpeechAnalyzer end-to-end ASR eval failed: \(error)\n", stderr)
                exit(1)
            }
            return
        }

        let datasetURL = URL(fileURLWithPath: opts.datasetPath)

        let dataset: EvalDataset
        do {
            dataset = try EvalDataset.load(from: datasetURL)
        } catch {
            fputs("Failed to load eval dataset at \(opts.datasetPath): \(error)\n", stderr)
            exit(1)
        }

        let cases = opts.limit.map { Array(dataset.cases.prefix($0)) } ?? dataset.cases
        print("Loaded SmallDiff Eval v\(dataset.version): \(cases.count) cases from \(opts.datasetPath)")

        if opts.dryRun {
            runDryCheck(cases: cases)
            return
        }

        guard !opts.targets.isEmpty else {
            fputs("No --target specified. Pass --dry-run, --vocab-eval, or at least one --target (e.g. --target apple or --target ollama:gemma4:e4b).\n", stderr)
            exit(2)
        }

        let llmClient = LLMClient()
        var summaries: [EvalRunSummary] = []

        for target in opts.targets {
            print("\n==> Evaluating \(target.label) (\(cases.count) cases)...")
            let summary = await evaluateTarget(
                target: target,
                cases: cases,
                options: opts,
                llmClient: llmClient
            )
            summaries.append(summary)
            print(String(
                format: "    Result: %d/%d (%.1f%%) | FPR: %.1f%% | P95: %dms | Proactive Gate: %@",
                summary.passedCases,
                summary.totalCases,
                summary.overallPassRate * 100,
                summary.falsePositiveRate * 100,
                summary.p95LatencyMs,
                summary.proactiveReady ? "PASS" : "FAIL"
            ))
        }

        let markdown = EvalScorer.formatMarkdownReport(summaries: summaries)
        print("\n\(markdown)\n")

        if let mdPath = opts.outputMarkdownPath {
            do {
                try markdown.write(toFile: mdPath, atomically: true, encoding: .utf8)
                print("Wrote Markdown report to \(mdPath)")
            } catch {
                fputs("Failed to write Markdown report: \(error)\n", stderr)
            }
        }

        if let jsonPath = opts.outputJSONPath {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(summaries)
                try data.write(to: URL(fileURLWithPath: jsonPath))
                print("Wrote JSON results to \(jsonPath)")
            } catch {
                fputs("Failed to write JSON output: \(error)\n", stderr)
            }
        }
    }

    private static func runDryCheck(cases: [EvalCase]) {
        var countsByCategory: [EvalCategory: Int] = [:]
        var countsByStyle: [RefineStyle: Int] = [:]
        var seenIDs = Set<String>()
        var syntheticResults: [EvalCaseResult] = []

        for item in cases {
            if !seenIDs.insert(item.id).inserted {
                fputs("Duplicate case ID: \(item.id)\n", stderr)
                exit(1)
            }
            countsByCategory[item.category, default: 0] += 1
            countsByStyle[item.style, default: 0] += 1

            // Validate every reference output passes its own case constraints!
            if item.expectedAction == .looksGood {
                let res = EvalScorer.evaluate(evalCase: item, outcome: .looksGood, latencyMs: 120)
                if !res.passed {
                    fputs("Dry-run failed on looks_good case \(item.id): \(res.failures)\n", stderr)
                    exit(1)
                }
                syntheticResults.append(res)
            } else {
                guard !item.referenceOutputs.isEmpty else {
                    fputs("Dry-run failed: changed case \(item.id) has empty referenceOutputs.\n", stderr)
                    exit(1)
                }
                for (refIdx, ref) in item.referenceOutputs.enumerated() {
                    let segments = WordDiffEngine.diff(original: item.input, revised: ref)
                    let outcome: RefineOutcome = .refined(original: item.input, revised: ref, segments: segments)
                    let res = EvalScorer.evaluate(evalCase: item, outcome: outcome, latencyMs: 250)
                    if !res.passed {
                        fputs("Reference output #\(refIdx) failed constraints on case \(item.id): \(res.failures)\n", stderr)
                        exit(1)
                    }
                    if refIdx == 0 {
                        syntheticResults.append(res)
                    }
                }
            }
        }

        print("Category breakdown:")
        for category in EvalCategory.allCases {
            print("  - \(category.displayName): \(countsByCategory[category, default: 0])")
        }
        print("Style breakdown: minimal=\(countsByStyle[.minimal, default: 0]), native=\(countsByStyle[.native, default: 0])")

        let summary = EvalScorer.summarize(modelLabel: "reference-oracle", provider: "dry_run", results: syntheticResults)
        print("Dry-run oracle verification: \(summary.passedCases)/\(summary.totalCases) passed | Proactive Gate: \(summary.proactiveReady ? "PASS" : "FAIL")")
        guard summary.passedCases == summary.totalCases && summary.proactiveReady else {
            fputs("Dry-run reference oracle did not achieve 100% pass!\n", stderr)
            exit(1)
        }
    }

    private static func evaluateTarget(
        target: EvalTarget,
        cases: [EvalCase],
        options: CLIOptions,
        llmClient: LLMClient
    ) async -> EvalRunSummary {
        var results: [EvalCaseResult] = []
        results.reserveCapacity(cases.count)

        for (index, item) in cases.enumerated() {
            let started = Date()
            do {
                let outcome = try await runSingleCase(
                    target: target,
                    evalCase: item,
                    options: options,
                    llmClient: llmClient
                )
                let elapsedMs = max(1, Int(Date().timeIntervalSince(started) * 1000))
                let res = EvalScorer.evaluate(evalCase: item, outcome: outcome, latencyMs: elapsedMs)
                results.append(res)
                let mark = res.passed ? "PASS" : "FAIL"
                print(String(format: "  [%2d/%2d] %@ %-32@ (%4dms)", index + 1, cases.count, mark, (item.id as NSString), elapsedMs))
            } catch {
                let elapsedMs = max(1, Int(Date().timeIntervalSince(started) * 1000))
                let res = EvalScorer.evaluateError(evalCase: item, error: error, latencyMs: elapsedMs)
                results.append(res)
                print(String(format: "  [%2d/%2d] ERR  %-32@ (%4dms) %@", index + 1, cases.count, (item.id as NSString), elapsedMs, error.localizedDescription))
            }
        }

        return EvalScorer.summarize(modelLabel: target.label, provider: target.providerName, results: results)
    }

    private static func runSingleCase(
        target: EvalTarget,
        evalCase: EvalCase,
        options: CLIOptions,
        llmClient: LLMClient
    ) async throws -> RefineOutcome {
        switch target {
        case .apple:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                return try await AppleEvalClient().refine(selectedText: evalCase.input, style: evalCase.style)
            }
            #endif
            throw RefineError.invalidConfiguration("Apple Intelligence eval requires macOS 26+ with Apple Silicon.")

        case .ollama(let model):
            let config = ServiceConfig(
                provider: .ollama,
                baseURLString: options.ollamaURL,
                modelName: model,
                timeoutSeconds: options.timeoutSeconds,
                defaultStyle: evalCase.style
            )
            return try await llmClient.refine(selectedText: evalCase.input, style: evalCase.style, config: config, apiKey: nil)

        case .openAI(let model):
            let config = ServiceConfig(
                provider: .openAICompatible,
                baseURLString: options.openAIURL,
                modelName: model,
                timeoutSeconds: options.timeoutSeconds,
                defaultStyle: evalCase.style
            )
            return try await llmClient.refine(selectedText: evalCase.input, style: evalCase.style, config: config, apiKey: options.apiKey)
        }
    }
}
