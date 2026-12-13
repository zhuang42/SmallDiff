import Foundation

public enum DiffOperation: String, Equatable, Sendable {
    case equal
    case delete
    case insert
}

public struct DiffSegment: Equatable, Sendable, Identifiable {
    public let id: Int
    public let operation: DiffOperation
    public let text: String

    public init(id: Int, operation: DiffOperation, text: String) {
        self.id = id
        self.operation = operation
        self.text = text
    }
}

public enum RefineStyle: String, Codable, CaseIterable, Sendable, Equatable, Identifiable {
    case minimal
    case native

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimal: return "Minimal"
        case .native: return "Native"
        }
    }

    public var shortDescription: String {
        switch self {
        case .minimal:
            return "Fix spelling, grammar, and broken collocations only."
        case .native:
            return "Rewrite stiff or literal phrasing into natural local English."
        }
    }
}

public enum RefineOutcome: Equatable, Sendable {
    case looksGood
    case refined(original: String, revised: String, segments: [DiffSegment])

    public var hasChanges: Bool {
        switch self {
        case .looksGood:
            return false
        case .refined:
            return true
        }
    }

    public var revisedText: String? {
        switch self {
        case .looksGood:
            return nil
        case .refined(_, let revised, _):
            return revised
        }
    }

    /// Fraction of alphanumeric word tokens changed relative to total word tokens in the diff.
    public var wordChangeRatio: Double {
        guard case .refined(_, _, let segments) = self else { return 0 }
        var totalWords = 0
        var changedWords = 0
        for segment in segments {
            let words = segment.text
                .split { $0.isWhitespace }
                .filter { token in
                    token.contains { $0.isLetter || $0.isNumber }
                }
            let count = words.count
            guard count > 0 else { continue }
            totalWords += count
            if segment.operation != .equal {
                changedWords += count
            }
        }
        guard totalWords > 0 else { return 0 }
        return Double(changedWords) / Double(totalWords)
    }

    /// When more than 55% of words change (typical of full-sentence Chinglish -> Native rewrites),
    /// a stacked Original / Suggested comparison is far easier to scan than inline red/green confetti.
    public var isFullSentenceRewrite: Bool {
        guard case .refined(let original, _, let segments) = self else { return false }
        let wordCount = original.split { $0.isWhitespace }.count
        guard wordCount >= 5 else { return false }
        let nonEqualSegments = segments.filter { $0.operation != .equal && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return wordChangeRatio > 0.55 || nonEqualSegments.count >= 6
    }
}

/// Captures an immutable fingerprint of the user's selected text & host input
/// so SmallDiff can verify that neither the field, selection, nor surrounding
/// text changed before replacing. Only `selectedText` is ever sent to the model;
/// `contextDigest` is an in-memory hash used purely for local staleness checks.
public struct SelectionAnchor: Equatable, Sendable {
    public let sourceID: String
    public let selectedText: String
    public let rangeLocation: Int?
    public let rangeLength: Int?
    public let contextDigest: String?

    public init(
        sourceID: String,
        selectedText: String,
        rangeLocation: Int? = nil,
        rangeLength: Int? = nil,
        contextDigest: String? = nil
    ) {
        self.sourceID = sourceID
        self.selectedText = selectedText
        self.rangeLocation = rangeLocation
        self.rangeLength = rangeLength
        self.contextDigest = contextDigest
    }

    /// Computes a deterministic local-only digest (SHA-256 hex) for staleness detection.
    public static func localDigest(_ text: String?) -> String? {
        guard let text else { return nil }
        return SHA256Digest.hex(Data(text.utf8))
    }
}

public enum ReplacementRejection: Error, Equatable, Sendable {
    case notReady
    case noChanges
    case selectionChanged

    public var userMessage: String {
        switch self {
        case .notReady:
            return "No refinement is ready to apply."
        case .noChanges:
            return "No changes needed."
        case .selectionChanged:
            return "Selection changed. Please re-select the text before replacing."
        }
    }
}

public enum RefineError: Error, Equatable, Sendable {
    case emptySelection
    case secureFieldBlocked
    case fullAccessRequired
    case invalidConfiguration(String)
    case unauthorized(Int)
    case timeout
    case localNetworkUnavailable(String)
    case networkUnavailable(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case invalidResponse(String)
    case cancelled

    public var userMessage: String {
        switch self {
        case .emptySelection:
            return "Select text first to refine."
        case .secureFieldBlocked:
            return "Refinement is disabled in password fields."
        case .fullAccessRequired:
            return "Enable Allow Full Access in Settings to connect to your model."
        case .invalidConfiguration(let detail):
            return detail
        case .unauthorized(let code):
            return "Authentication failed (HTTP \(code)). Check your API key."
        case .timeout:
            return "Request timed out. Original text was kept."
        case .localNetworkUnavailable(let detail):
            return detail.isEmpty
                ? "Local network service is unreachable. Check Wi-Fi, Ollama host, and Local Network permission."
                : detail
        case .networkUnavailable(let detail):
            return detail.isEmpty ? "Network unavailable. Check your connection." : detail
        case .httpError(let code, let message):
            if message.isEmpty {
                return "Server returned HTTP \(code)."
            }
            return "Server error (HTTP \(code)): \(message)"
        case .emptyResponse:
            return "Model returned an empty response. Original text was kept."
        case .invalidResponse(let detail):
            return detail
        case .cancelled:
            return "Cancelled."
        }
    }

    public var isRetryable: Bool {
        switch self {
        case .timeout, .localNetworkUnavailable, .networkUnavailable, .httpError, .emptyResponse, .invalidResponse, .unauthorized:
            return true
        case .emptySelection, .secureFieldBlocked, .fullAccessRequired, .invalidConfiguration, .cancelled:
            return false
        }
    }
}

/// Pure-Swift SHA-256 implementation so SmallDiffCore has zero platform/external dependencies.
enum SHA256Digest {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hex(_ data: Data) -> String {
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while (bytes.count % 64) != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> shift) & 0xff))
        }

        var h0: UInt32 = 0x6a09e667
        var h1: UInt32 = 0xbb67ae85
        var h2: UInt32 = 0x3c6ef372
        var h3: UInt32 = 0xa54ff53a
        var h4: UInt32 = 0x510e527f
        var h5: UInt32 = 0x9b05688c
        var h6: UInt32 = 0x1f83d9ab
        var h7: UInt32 = 0x5be0cd19

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let offset = chunkStart + i * 4
                w[i] = (UInt32(bytes[offset]) << 24)
                    | (UInt32(bytes[offset + 1]) << 16)
                    | (UInt32(bytes[offset + 2]) << 8)
                    | UInt32(bytes[offset + 3])
            }
            for i in 16..<64 {
                let s0 = rightRotate(w[i - 15], by: 7) ^ rightRotate(w[i - 15], by: 18) ^ (w[i - 15] >> 3)
                let s1 = rightRotate(w[i - 2], by: 17) ^ rightRotate(w[i - 2], by: 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7
            for i in 0..<64 {
                let s1 = rightRotate(e, by: 6) ^ rightRotate(e, by: 11) ^ rightRotate(e, by: 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = h &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rightRotate(a, by: 2) ^ rightRotate(a, by: 13) ^ rightRotate(a, by: 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                h = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
            h5 = h5 &+ f
            h6 = h6 &+ g
            h7 = h7 &+ h
        }

        let words = [h0, h1, h2, h3, h4, h5, h6, h7]
        return words.map { String(format: "%08x", $0) }.joined()
    }

    private static func rightRotate(_ value: UInt32, by count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }
}
