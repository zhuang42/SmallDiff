import Foundation

public enum WordDiffEngine {
    /// Produces a lossless word-level diff between `original` and `revised`.
    /// Concatenating all non-insert segments yields `original`; concatenating all non-delete segments yields `revised`.
    public static func diff(original: String, revised: String) -> [DiffSegment] {
        if original == revised {
            if original.isEmpty {
                return []
            }
            return [DiffSegment(id: 0, operation: .equal, text: original)]
        }

        let oldTokens = tokenize(original)
        let newTokens = tokenize(revised)

        // Trim common prefix and suffix tokens to keep the DP table compact and fast.
        var prefixCount = 0
        let minCount = min(oldTokens.count, newTokens.count)
        while prefixCount < minCount && oldTokens[prefixCount] == newTokens[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        let maxSuffix = min(oldTokens.count - prefixCount, newTokens.count - prefixCount)
        while suffixCount < maxSuffix
            && oldTokens[oldTokens.count - 1 - suffixCount] == newTokens[newTokens.count - 1 - suffixCount] {
            suffixCount += 1
        }

        let oldMid = Array(oldTokens[prefixCount..<(oldTokens.count - suffixCount)])
        let newMid = Array(newTokens[prefixCount..<(newTokens.count - suffixCount)])

        var rawOps: [(DiffOperation, String)] = []
        rawOps.reserveCapacity(oldTokens.count + newTokens.count)

        if prefixCount > 0 {
            rawOps.append((.equal, oldTokens[0..<prefixCount].joined()))
        }

        if oldMid.isEmpty {
            if !newMid.isEmpty {
                rawOps.append((.insert, newMid.joined()))
            }
        } else if newMid.isEmpty {
            rawOps.append((.delete, oldMid.joined()))
        } else if oldMid.count * newMid.count <= 250_000 {
            rawOps.append(contentsOf: lcsDiff(oldMid, newMid))
        } else {
            // Memory-safe fallback for very large selections (especially inside iOS keyboard extension limits).
            rawOps.append((.delete, oldMid.joined()))
            rawOps.append((.insert, newMid.joined()))
        }

        if suffixCount > 0 {
            rawOps.append((.equal, oldTokens[(oldTokens.count - suffixCount)...].joined()))
        }

        return coalesce(rawOps)
    }

    /// Losslessly splits text into tokens preserving URLs, code identifiers (`retry_count`),
    /// contractions (`I'll` / `I’ll`), version/decimal numbers, newlines, spaces, and punctuation.
    public static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(text)
        let count = chars.count
        var i = 0

        while i < count {
            let c = chars[i]

            // 1. Newlines (\r\n or \n or \r)
            if c == "\r" {
                if i + 1 < count && chars[i + 1] == "\n" {
                    tokens.append("\r\n")
                    i += 2
                } else {
                    tokens.append("\r")
                    i += 1
                }
                continue
            }
            if c == "\n" {
                tokens.append("\n")
                i += 1
                continue
            }

            // 2. Horizontal whitespace run
            if c == " " || c == "\t" {
                let start = i
                while i < count && (chars[i] == " " || chars[i] == "\t") {
                    i += 1
                }
                tokens.append(String(chars[start..<i]))
                continue
            }

            // 3. URL token (http:// or https://)
            if let urlEnd = matchURL(in: chars, from: i) {
                tokens.append(String(chars[i..<urlEnd]))
                i = urlEnd
                continue
            }

            // 4. Word / identifier / contraction / number token
            if isWordCore(c) {
                let start = i
                i += 1
                while i < count {
                    let cur = chars[i]
                    if isWordCore(cur) {
                        i += 1
                    } else if (cur == "'" || cur == "’")
                        && i + 1 < count
                        && isWordCore(chars[i + 1]) {
                        i += 1
                    } else if cur == "."
                        && i + 1 < count
                        && chars[i + 1].isNumber
                        && (chars[i - 1].isNumber || chars[i - 1] == "v" || chars[i - 1] == "V") {
                        i += 1
                    } else if cur == "-"
                        && i + 1 < count
                        && isWordCore(chars[i + 1]) {
                        i += 1
                    } else {
                        break
                    }
                }
                tokens.append(String(chars[start..<i]))
                continue
            }

            // 5. Single punctuation / symbol / other character
            tokens.append(String(c))
            i += 1
        }

        return tokens
    }

    private static func isWordCore(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_"
    }

    private static func matchURL(in chars: [Character], from start: Int) -> Int? {
        let httpPrefix: [Character] = Array("http://")
        let httpsPrefix: [Character] = Array("https://")

        let hasHTTP = startsWith(chars, at: start, prefix: httpPrefix)
        let hasHTTPS = startsWith(chars, at: start, prefix: httpsPrefix)
        guard hasHTTP || hasHTTPS else { return nil }

        let prefixLen = hasHTTPS ? httpsPrefix.count : httpPrefix.count
        var end = start + prefixLen
        while end < chars.count {
            let c = chars[end]
            if c.isWhitespace || c == "<" || c == ">" || c == "\"" {
                break
            }
            end += 1
        }
        guard end > start + prefixLen else { return nil }

        // Trim trailing sentence punctuation so `https://example.com.` splits the period out cleanly.
        let trailingPunct: Set<Character> = [".", ",", ";", ":", "!", "?"]
        while end > start + prefixLen && trailingPunct.contains(chars[end - 1]) {
            end -= 1
        }
        return end
    }

    private static func startsWith(_ chars: [Character], at index: Int, prefix: [Character]) -> Bool {
        guard index + prefix.count <= chars.count else { return false }
        for offset in 0..<prefix.count {
            if chars[index + offset].lowercased() != String(prefix[offset]) {
                return false
            }
        }
        return true
    }

    private static func lcsDiff(_ old: [String], _ new: [String]) -> [(DiffOperation, String)] {
        let m = old.count
        let n = new.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)

        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if old[i] == new[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        var ops: [(DiffOperation, String)] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if old[i] == new[j] {
                ops.append((.equal, old[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                // Prefer delete before insert for cleaner reading order.
                ops.append((.delete, old[i]))
                i += 1
            } else {
                ops.append((.insert, new[j]))
                j += 1
            }
        }
        while i < m {
            ops.append((.delete, old[i]))
            i += 1
        }
        while j < n {
            ops.append((.insert, new[j]))
            j += 1
        }
        return ops
    }

    private static func coalesce(_ rawOps: [(DiffOperation, String)]) -> [DiffSegment] {
        var merged: [(DiffOperation, String)] = []
        for (op, text) in rawOps where !text.isEmpty {
            if let lastIndex = merged.indices.last, merged[lastIndex].0 == op {
                merged[lastIndex].1.append(text)
            } else {
                merged.append((op, text))
            }
        }
        return merged.enumerated().map { idx, entry in
            DiffSegment(id: idx, operation: entry.0, text: entry.1)
        }
    }
}
