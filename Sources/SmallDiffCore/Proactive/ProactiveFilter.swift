import Foundation

/// Empirical timing & contextual thresholds for macOS Proactive suggestions, grounded in HCI keystroke studies:
/// - Fuchs & Krivokapic (Frontiers in Psychology, 2016): sentence-final typing boundary pauses ~1.26s vs ~0.33s between words.
/// - Medimorec & Risko (2017) & Barkaoui (2019, SSLA): L2 English cognitive planning pauses sit in the 1.0–2.0s band.
/// - Zhang et al. (Google DeepMind / Cornell, 2026, arXiv:2609.01588): Sentence End + 1.0s idle trigger, lightweight peripheral cue, ~15s auto-fadeout.
public enum ProactiveTriggerKind: String, Equatable, Sendable {
    case sentenceEnd
    case idlePause
}

public enum ProactiveTimings {
    /// Wait after typing stops before inspecting a sentence that ends with terminal punctuation (`.`, `?`, `!`).
    public static let sentenceEndDelayMs: Int = 1_000
    /// Wait after typing stops before inspecting an unpunctuated sentence (e.g., Slack/chat drafts without trailing period).
    public static let idlePauseDelayMs: Int = 2_200
    /// Suppress proactive probing right after Backspace/Delete bursts (covert self-revision).
    public static let postDeletionCooldownMs: Int = 1_200
    /// Auto-fadeout window when the user ignores a floating proactive chip without explicit dismissal.
    public static let chipAutoFadeSeconds: TimeInterval = 14.0
}

public enum ProactivePrefilterDecision: Equatable, Sendable {
    case eligible(trigger: ProactiveTriggerKind)
    case skip(reason: String)

    public var isEligible: Bool {
        if case .eligible = self { return true }
        return false
    }
}

/// Zero-latency (<1ms) local pre-LLM contextual filter preventing wasted on-device inference
/// on non-prose inputs (code editors, terminals, URLs, Chinese-only messages, short fragments).
public enum ProactivePrefilter {
    public static let minCharacters: Int = 18
    public static let maxCharacters: Int = 400
    public static let minWordCount: Int = 4
    public static let minEnglishLetterRatio: Double = 0.65

    /// Terminals, code editors, password managers, and command launchers where proactive prose checks are intrusive.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "dev.zed.Zed",
        "com.jetbrains.intellij",
        "com.jetbrains.pycharm",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.raycast.macos",
        "com.runningwithcrayons.Alfred",
        "com.apple.Spotlight"
    ]

    private static let commandPrefixes: [String] = [
        "/", "./", "../", "~/", "$ ", "sudo ", "git ", "npm ", "pnpm ", "yarn ",
        "curl ", "ssh ", "cd ", "ls ", "cat ", "rg ", "grep ", "swift ", "python",
        "docker ", "kubectl ", "brew ", "http://", "https://"
    ]

    private static let codeSyntaxMarkers: [String] = [
        "{", "}", "=>", "->", "::", "==", "!=", "<=", ">=", "</", "/>", "();", "[]", "&&", "||"
    ]

    public static func endsWithSentencePunctuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return false }
        let terminal: Set<Character> = [".", "?", "!"]
        if terminal.contains(last) {
            return true
        }
        // Handle closing quote/paren after terminal punctuation (e.g., `...chance?"`)
        let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]"]
        if closers.contains(last), trimmed.count >= 2 {
            let before = trimmed[trimmed.index(before: trimmed.index(before: trimmed.endIndex))]
            return terminal.contains(before)
        }
        return false
    }

    public static func evaluate(
        sentence: String,
        bundleIdentifier: String?,
        isLocalEndpoint: Bool,
        isLowPowerMode: Bool,
        elapsedIdleMs: Int,
        excludedBundleIDs: Set<String> = defaultExcludedBundleIDs
    ) -> ProactivePrefilterDecision {
        guard isLocalEndpoint else {
            return .skip(reason: "requires_on_device_endpoint")
        }
        guard !isLowPowerMode else {
            return .skip(reason: "low_power_mode")
        }
        if let bundleIdentifier, excludedBundleIDs.contains(bundleIdentifier) {
            return .skip(reason: "excluded_app")
        }

        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minCharacters else {
            return .skip(reason: "too_short")
        }
        guard trimmed.count <= maxCharacters else {
            return .skip(reason: "too_long")
        }

        // Skip multi-line blocks (Proactive operates strictly on single sentences).
        if trimmed.contains("\n") || trimmed.contains("\r") {
            return .skip(reason: "multiline")
        }

        let lower = trimmed.lowercased()
        for prefix in commandPrefixes where lower.hasPrefix(prefix) {
            return .skip(reason: "command_or_url")
        }
        for marker in codeSyntaxMarkers where trimmed.contains(marker) {
            return .skip(reason: "code_syntax")
        }

        // Ensure the sentence is predominantly natural English letters (avoid wasting inference on CJK / numeric tables).
        var asciiLetters = 0
        var totalLettersOrDigits = 0
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                totalLettersOrDigits += 1
                if (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
                    asciiLetters += 1
                }
            }
        }
        guard totalLettersOrDigits > 0 else {
            return .skip(reason: "no_alphanumerics")
        }
        let ratio = Double(asciiLetters) / Double(totalLettersOrDigits)
        guard ratio >= minEnglishLetterRatio else {
            return .skip(reason: "low_english_ratio")
        }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= minWordCount else {
            return .skip(reason: "too_few_words")
        }

        let hasTerminalPunctuation = endsWithSentencePunctuation(trimmed)
        if hasTerminalPunctuation {
            guard elapsedIdleMs >= ProactiveTimings.sentenceEndDelayMs else {
                return .skip(reason: "waiting_sentence_end_pause")
            }
            return .eligible(trigger: .sentenceEnd)
        } else {
            guard elapsedIdleMs >= ProactiveTimings.idlePauseDelayMs else {
                return .skip(reason: "waiting_idle_pause")
            }
            return .eligible(trigger: .idlePause)
        }
    }
}

/// Post-LLM noise & safety filter for Proactive suggestions.
/// Suppresses trivial nitpicks (smart-quote swaps, casual trailing-period / sentence-initial capitalization only)
/// and blocks unsafe anti-chat expansions so Proactive only speaks when an edit genuinely helps.
public enum ProactiveSignificanceFilter {
    private static let chatterPrefixes: [String] = [
        "sure,", "sure!", "certainly", "here is", "here's",
        "revised:", "corrected:", "refined:", "fixed:", "output:", "```"
    ]

    public static func isWorthSurfacing(original: String, revised: String) -> Bool {
        let origTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let revTrimmed = revised.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !origTrimmed.isEmpty, !revTrimmed.isEmpty, origTrimmed != revTrimmed else {
            return false
        }

        // Anti-chat / safety guard: never surface multi-line answers, chatter wrappers, or runaway expansions.
        if revTrimmed.contains("\n") && !origTrimmed.contains("\n") {
            return false
        }
        let maxAllowedLen = max(origTrimmed.count * 2, origTrimmed.count + 48)
        if revTrimmed.count > maxAllowedLen {
            return false
        }
        let revLower = revTrimmed.lowercased()
        for prefix in chatterPrefixes where revLower.hasPrefix(prefix) {
            return false
        }

        // Suppress pure typography/whitespace normalization (e.g. straight vs curly apostrophe or double space).
        if normalizeTypography(origTrimmed) == normalizeTypography(revTrimmed) {
            return false
        }

        // Suppress casual-chat-only casing or single trailing period/comma nitpicks when every word token is identical.
        // Example suppressed: "sounds good to me" -> "Sounds good to me."
        // Example allowed:    "i'll probally miss standup" -> "I'll probably miss standup." (word changed!)
        if normalizedWordSignature(origTrimmed) == normalizedWordSignature(revTrimmed) {
            return false
        }

        return true
    }

    private static func normalizeTypography(_ text: String) -> String {
        let replaced = text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")
        return replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func normalizedWordSignature(_ text: String) -> [String] {
        let clean = normalizeTypography(text).lowercased()
        let punct = CharacterSet(charactersIn: ".,;:!?\"'()[]{}")
        return clean
            .split(whereSeparator: { $0.isWhitespace })
            .map { token in
                String(token).trimmingCharacters(in: punct)
            }
            .filter { !$0.isEmpty }
    }
}
