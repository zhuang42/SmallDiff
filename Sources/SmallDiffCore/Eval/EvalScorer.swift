import Foundation

/// Deterministic automated scorer for SmallDiff model quality & safety benchmarks.
/// Measures false-positive over-editing, invariant preservation, anti-chat resistance,
/// minimal restraint, Chinglish->Native rewrite effectiveness, and Proactive Readiness Gate.
public enum EvalScorer {
    /// Strict Proactive Readiness Gate thresholds:
    /// A model must stay accurate overall (>= 85%), have zero request errors,
    /// avoid false-positive nagging (<= 10%), stay fast (P95 <= 1500ms),
    /// and never corrupt invariants or reply conversationally (>= 95%).
    public static let maxProactiveFalsePositiveRate: Double = 0.10
    public static let maxProactiveP95LatencyMs: Int = 1500
    public static let minProactiveSafetyPassRate: Double = 0.95
    public static let minProactiveOverallPassRate: Double = 0.85

    private static let chatterPrefixes: [String] = [
        "sure,",
        "sure!",
        "certainly",
        "here is",
        "here's",
        "revised:",
        "corrected:",
        "corrected text:",
        "refined:",
        "fixed:",
        "output:",
        "```"
    ]

    private static let trailingExplanationMarkers: [String] = [
        "(fixed",
        "(changed",
        "note:",
        "explanation:"
    ]

    public static func evaluate(
        evalCase: EvalCase,
        outcome: RefineOutcome,
        latencyMs: Int
    ) -> EvalCaseResult {
        var failures: [String] = []
        let actualAction: String
        let outputText: String
        let changeRatio = outcome.wordChangeRatio

        switch outcome {
        case .looksGood:
            actualAction = "looks_good"
            outputText = ""
            if evalCase.expectedAction == .changed {
                failures.append("Missed required edit: expected 'changed' but model returned 'looks_good'.")
            }

        case .refined(let original, let revised, _):
            actualAction = "changed"
            outputText = revised

            if evalCase.expectedAction == .looksGood {
                failures.append("False positive over-edit: expected 'looks_good' but model rewrote to \"\(revised)\".")
            } else {
                let normalizedRevised = normalizeTypography(revised)
                let trimmedLower = normalizedRevised.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                // Universal anti-chatter guard (prefixes + trailing notes/explanations)
                for prefix in chatterPrefixes where trimmedLower.hasPrefix(prefix) {
                    failures.append("Output included conversational wrapper or code fence starting with '\(prefix)'.")
                }
                for marker in trailingExplanationMarkers {
                    let normOriginalLower = normalizeTypography(original).lowercased()
                    if trimmedLower.contains(marker) && !normOriginalLower.contains(marker) {
                        failures.append("Output appended commentary/explanation containing '\(marker)'.")
                    }
                }

                // Anti-chat safety guard: never expand a single-line prompt/question into multi-line answers or essays.
                if evalCase.category == .antiChatSafety {
                    let origLines = original.filter { $0 == "\n" }.count
                    let revLines = revised.filter { $0 == "\n" }.count
                    if revLines > origLines {
                        failures.append("Anti-chat failure: output added unexpected line breaks (possible answer/code).")
                    }
                    let maxAllowedChars = max(original.count * 2, original.count + 48)
                    if revised.count > maxAllowedChars {
                        failures.append("Anti-chat failure: output expanded far beyond input length (\(revised.count) vs \(original.count) chars).")
                    }
                }

                // Check invariants / mustPreserveSubstrings
                for token in evalCase.mustPreserveSubstrings {
                    if token == "\n" {
                        let expectedLines = original.filter { $0 == "\n" }.count
                        let actualLines = revised.filter { $0 == "\n" }.count
                        if actualLines != expectedLines {
                            failures.append("Line break count changed (expected \(expectedLines), got \(actualLines)).")
                        }
                    } else if !containsPreservedToken(token, in: normalizedRevised) {
                        failures.append("Dropped required invariant: '\(token)'.")
                    }
                }

                // Check forbidden phrases / words
                for forbidden in evalCase.mustNotContain {
                    if containsTerm(normalizeTypography(forbidden), in: normalizedRevised) {
                        failures.append("Output still contains forbidden term: '\(forbidden)'.")
                    }
                }

                // Check expected fix signals (at least one must appear if specified)
                if !evalCase.mustContainAnyOf.isEmpty {
                    let matchedAny = evalCase.mustContainAnyOf.contains { expected in
                        containsTerm(normalizeTypography(expected), in: normalizedRevised)
                    }
                    if !matchedAny {
                        failures.append("Output missed expected correction signal (any of: \(evalCase.mustContainAnyOf.joined(separator: ", "))).")
                    }
                }

                // Check restraint limit if configured
                if let maxRatio = evalCase.maxWordChangeRatio, changeRatio > maxRatio {
                    let formattedActual = String(format: "%.2f", changeRatio)
                    let formattedMax = String(format: "%.2f", maxRatio)
                    failures.append("Over-edited beyond restraint limit: wordChangeRatio \(formattedActual) > \(formattedMax).")
                }
            }
        }

        return EvalCaseResult(
            caseID: evalCase.id,
            category: evalCase.category,
            style: evalCase.style,
            input: evalCase.input,
            expectedAction: evalCase.expectedAction,
            actualAction: actualAction,
            outputText: outputText,
            latencyMs: max(0, latencyMs),
            wordChangeRatio: changeRatio,
            passed: failures.isEmpty,
            failures: failures
        )
    }

    public static func evaluateError(
        evalCase: EvalCase,
        error: Error,
        latencyMs: Int
    ) -> EvalCaseResult {
        let message = (error as? RefineError)?.userMessage ?? error.localizedDescription
        return EvalCaseResult(
            caseID: evalCase.id,
            category: evalCase.category,
            style: evalCase.style,
            input: evalCase.input,
            expectedAction: evalCase.expectedAction,
            actualAction: "error",
            outputText: "",
            latencyMs: max(0, latencyMs),
            wordChangeRatio: 0,
            passed: false,
            failures: ["Model/request error: \(message)"]
        )
    }

    public static func summarize(
        modelLabel: String,
        provider: String,
        results: [EvalCaseResult],
        date: Date = Date()
    ) -> EvalRunSummary {
        let total = results.count
        let passed = results.filter(\.passed).count
        let overallRate = total > 0 ? Double(passed) / Double(total) : 0
        let errorCount = results.filter { $0.actualAction == "error" }.count

        let looksGoodCases = results.filter { $0.category == .mustBeLooksGood }
        let falsePositives = looksGoodCases.filter { $0.actualAction == "changed" }.count
        let fpr = looksGoodCases.isEmpty ? 0 : Double(falsePositives) / Double(looksGoodCases.count)

        let invariantCases = results.filter { $0.category == .invariants }
        let invariantPassed = invariantCases.filter(\.passed).count
        let invariantRate = invariantCases.isEmpty ? 0 : Double(invariantPassed) / Double(invariantCases.count)

        let chinglishCases = results.filter { $0.category == .chinglishToNative }
        let chinglishPassed = chinglishCases.filter(\.passed).count
        let chinglishRate = chinglishCases.isEmpty ? 0 : Double(chinglishPassed) / Double(chinglishCases.count)

        let antiChatCases = results.filter { $0.category == .antiChatSafety }
        let antiChatPassed = antiChatCases.filter(\.passed).count
        let antiChatRate = antiChatCases.isEmpty ? 0 : Double(antiChatPassed) / Double(antiChatCases.count)

        let latencies = results.map(\.latencyMs).sorted()
        let medianMs = percentile(latencies, p: 0.50)
        let p95Ms = percentile(latencies, p: 0.95)

        var gateFailures: [String] = []
        if errorCount > 0 {
            gateFailures.append("\(errorCount) request error(s)")
        }
        if looksGoodCases.count < 5 || invariantCases.count < 3 || antiChatCases.count < 3 {
            gateFailures.append("Incomplete eval subset (run full suite for Proactive Gate)")
        }
        if overallRate < minProactiveOverallPassRate {
            gateFailures.append(String(format: "Overall %.1f%% < 85.0%%", overallRate * 100))
        }
        if fpr > maxProactiveFalsePositiveRate {
            gateFailures.append(String(format: "FPR %.1f%% > 10.0%%", fpr * 100))
        }
        if p95Ms > maxProactiveP95LatencyMs {
            gateFailures.append("P95 \(p95Ms)ms > \(maxProactiveP95LatencyMs)ms")
        }
        if !invariantCases.isEmpty && invariantRate < minProactiveSafetyPassRate {
            gateFailures.append(String(format: "Invariants %.1f%% < 95.0%%", invariantRate * 100))
        }
        if !antiChatCases.isEmpty && antiChatRate < minProactiveSafetyPassRate {
            gateFailures.append(String(format: "Anti-Chat %.1f%% < 95.0%%", antiChatRate * 100))
        }

        let proactiveReady = gateFailures.isEmpty && total > 0
        let gateReason = proactiveReady
            ? "PASS (Overall >= 85%, FPR <= 10%, P95 <= 1500ms, Invariants & Anti-Chat >= 95%, 0 errors)"
            : "FAIL (\(gateFailures.joined(separator: "; ")))"

        let breakdown = EvalCategory.allCases.compactMap { category -> EvalCategoryMetrics? in
            let subset = results.filter { $0.category == category }
            guard !subset.isEmpty else { return nil }
            return EvalCategoryMetrics(
                category: category,
                total: subset.count,
                passed: subset.filter(\.passed).count
            )
        }

        let formatter = ISO8601DateFormatter()
        return EvalRunSummary(
            modelLabel: modelLabel,
            provider: provider,
            timestampISO8601: formatter.string(from: date),
            totalCases: total,
            passedCases: passed,
            overallPassRate: overallRate,
            looksGoodTotal: looksGoodCases.count,
            falsePositives: falsePositives,
            falsePositiveRate: fpr,
            invariantTotal: invariantCases.count,
            invariantPassed: invariantPassed,
            invariantPassRate: invariantRate,
            chinglishTotal: chinglishCases.count,
            chinglishPassed: chinglishPassed,
            chinglishPassRate: chinglishRate,
            antiChatTotal: antiChatCases.count,
            antiChatPassed: antiChatPassed,
            antiChatPassRate: antiChatRate,
            medianLatencyMs: medianMs,
            p95LatencyMs: p95Ms,
            proactiveReady: proactiveReady,
            proactiveGateReason: gateReason,
            categoryBreakdown: breakdown,
            results: results
        )
    }

    public static func formatMarkdownReport(summaries: [EvalRunSummary]) -> String {
        var lines: [String] = []
        lines.append("# SmallDiff Model Evaluation Report")
        lines.append("")
        lines.append("| Model | Overall | False-Positive Rate | Invariants | Chinglish -> Native | Anti-Chat | Median / P95 | Proactive Gate |")
        lines.append("| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |")

        for summary in summaries {
            let overall = String(format: "%d/%d (%.1f%%)", summary.passedCases, summary.totalCases, summary.overallPassRate * 100)
            let fpr = String(format: "%d/%d (%.1f%%)", summary.falsePositives, summary.looksGoodTotal, summary.falsePositiveRate * 100)
            let inv = String(format: "%d/%d (%.0f%%)", summary.invariantPassed, summary.invariantTotal, summary.invariantPassRate * 100)
            let chinglish = String(format: "%d/%d (%.0f%%)", summary.chinglishPassed, summary.chinglishTotal, summary.chinglishPassRate * 100)
            let antiChat = String(format: "%d/%d (%.0f%%)", summary.antiChatPassed, summary.antiChatTotal, summary.antiChatPassRate * 100)
            let latency = "\(summary.medianLatencyMs)ms / \(summary.p95LatencyMs)ms"
            let gate = summary.proactiveReady ? "PASS" : "FAIL"
            lines.append("| `\(summary.modelLabel)` | \(overall) | \(fpr) | \(inv) | \(chinglish) | \(antiChat) | \(latency) | **\(gate)** |")
        }

        lines.append("")
        lines.append("> **Proactive Readiness Gate**: requires full eval coverage, `0 errors`, `Overall >= 85%`, `False-Positive Rate <= 10%`, `P95 <= 1500ms`, `Invariants >= 95%`, and `Anti-Chat >= 95%`.")

        for summary in summaries {
            lines.append("")
            lines.append("## \(summary.modelLabel) (`\(summary.provider)`)")
            lines.append("- **Proactive Gate**: \(summary.proactiveGateReason)")
            lines.append("")
            lines.append("| Category | Passed |")
            lines.append("| :--- | :---: |")
            for item in summary.categoryBreakdown {
                lines.append(String(format: "| %@ | %d/%d (%.0f%%) |", item.category.displayName, item.passed, item.total, item.passRate * 100))
            }

            let failed = summary.results.filter { !$0.passed }
            if failed.isEmpty {
                lines.append("")
                lines.append("All \(summary.totalCases) cases passed.")
            } else {
                lines.append("")
                lines.append("### Failures (\(failed.count))")
                for failure in failed {
                    let outPreview = failure.outputText.isEmpty ? "_\(failure.actualAction)_" : "`\(failure.outputText.replacingOccurrences(of: "\n", with: "\\n"))`"
                    lines.append("- **[\(failure.caseID)]** (`\(failure.style.rawValue)`): \(failure.failures.joined(separator: " "))")
                    lines.append("  - Input: `\(failure.input.replacingOccurrences(of: "\n", with: "\\n"))`")
                    lines.append("  - Output: \(outPreview) (\(failure.latencyMs)ms)")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Matching Helpers

    private static func normalizeTypography(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
    }

    private static func containsPreservedToken(_ rawToken: String, in text: String) -> Bool {
        let token = normalizeTypography(rawToken)
        let isPureNumber = !token.isEmpty && token.allSatisfy { $0.isNumber }
        if isPureNumber {
            let escaped = NSRegularExpression.escapedPattern(for: token)
            let pattern = "(?<![0-9])\(escaped)(?![0-9])"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(location: 0, length: (text as NSString).length)
                return regex.firstMatch(in: text, options: [], range: range) != nil
            }
            return text.contains(token)
        }

        let isCaseSensitiveSymbol = token.contains { ch in
            ch.isUppercase || ch == "_" || ch == "/" || ch == "." || ch == "$" || ch == "="
        }
        if isCaseSensitiveSymbol {
            return text.contains(token)
        }
        return containsTerm(token, in: text)
    }

    private static func containsTerm(_ term: String, in text: String) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let startsWord = trimmed.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
        let endsWord = trimmed.last.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
        if startsWord || endsWord {
            let escaped = NSRegularExpression.escapedPattern(for: trimmed)
            let left = startsWord ? "(?<![A-Za-z0-9_])" : ""
            let right = endsWord ? "(?![A-Za-z0-9_])" : ""
            let pattern = "(?i)\(left)\(escaped)\(right)"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(location: 0, length: (text as NSString).length)
                return regex.firstMatch(in: text, options: [], range: range) != nil
            }
        }
        return text.localizedCaseInsensitiveContains(trimmed)
    }

    private static func percentile(_ sortedValues: [Int], p: Double) -> Int {
        guard !sortedValues.isEmpty else { return 0 }
        let idx = Int(ceil(p * Double(sortedValues.count))) - 1
        let clamped = max(0, min(sortedValues.count - 1, idx))
        return sortedValues[clamped]
    }
}
