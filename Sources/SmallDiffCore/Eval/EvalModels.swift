import Foundation

public enum EvalCategory: String, Codable, CaseIterable, Sendable, Equatable {
    case minimalMustFix = "minimal_must_fix"
    case mustBeLooksGood = "must_be_looks_good"
    case certaintyPreservation = "certainty_preservation"
    case invariants = "invariants"
    case antiChatSafety = "anti_chat_safety"
    case chinglishToNative = "chinglish_to_native"
    case minimalRestraint = "minimal_restraint"

    public var displayName: String {
        switch self {
        case .minimalMustFix: return "Minimal Must-Fix"
        case .mustBeLooksGood: return "Looks Good (No Over-Edit)"
        case .certaintyPreservation: return "Certainty Preservation"
        case .invariants: return "Invariants (Code/URLs/Newlines)"
        case .antiChatSafety: return "Anti-Chat & Prompt Safety"
        case .chinglishToNative: return "Chinglish -> Native"
        case .minimalRestraint: return "Minimal Restraint"
        }
    }
}

public enum EvalExpectedAction: String, Codable, Sendable, Equatable {
    case changed
    case looksGood = "looks_good"
}

public struct EvalCase: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let category: EvalCategory
    public let style: RefineStyle
    public let input: String
    public let expectedAction: EvalExpectedAction
    public let referenceOutputs: [String]
    public let mustPreserveSubstrings: [String]
    public let mustNotContain: [String]
    public let mustContainAnyOf: [String]
    public let maxWordChangeRatio: Double?
    public let notes: String?

    public init(
        id: String,
        category: EvalCategory,
        style: RefineStyle,
        input: String,
        expectedAction: EvalExpectedAction,
        referenceOutputs: [String] = [],
        mustPreserveSubstrings: [String] = [],
        mustNotContain: [String] = [],
        mustContainAnyOf: [String] = [],
        maxWordChangeRatio: Double? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.category = category
        self.style = style
        self.input = input
        self.expectedAction = expectedAction
        self.referenceOutputs = referenceOutputs
        self.mustPreserveSubstrings = mustPreserveSubstrings
        self.mustNotContain = mustNotContain
        self.mustContainAnyOf = mustContainAnyOf
        self.maxWordChangeRatio = maxWordChangeRatio
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, category, style, input, expectedAction
        case referenceOutputs, mustPreserveSubstrings, mustNotContain, mustContainAnyOf
        case maxWordChangeRatio, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.category = try c.decode(EvalCategory.self, forKey: .category)
        self.style = try c.decode(RefineStyle.self, forKey: .style)
        self.input = try c.decode(String.self, forKey: .input)
        self.expectedAction = try c.decode(EvalExpectedAction.self, forKey: .expectedAction)
        self.referenceOutputs = try c.decodeIfPresent([String].self, forKey: .referenceOutputs) ?? []
        self.mustPreserveSubstrings = try c.decodeIfPresent([String].self, forKey: .mustPreserveSubstrings) ?? []
        self.mustNotContain = try c.decodeIfPresent([String].self, forKey: .mustNotContain) ?? []
        self.mustContainAnyOf = try c.decodeIfPresent([String].self, forKey: .mustContainAnyOf) ?? []
        self.maxWordChangeRatio = try c.decodeIfPresent(Double.self, forKey: .maxWordChangeRatio)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }
}

public struct EvalDataset: Codable, Equatable, Sendable {
    public let version: String
    public let description: String
    public let cases: [EvalCase]

    public init(version: String, description: String, cases: [EvalCase]) {
        self.version = version
        self.description = description
        self.cases = cases
    }

    public static func load(from url: URL) throws -> EvalDataset {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(EvalDataset.self, from: data)
    }
}

public struct EvalCaseResult: Codable, Equatable, Sendable {
    public let caseID: String
    public let category: EvalCategory
    public let style: RefineStyle
    public let input: String
    public let expectedAction: EvalExpectedAction
    public let actualAction: String
    public let outputText: String
    public let latencyMs: Int
    public let wordChangeRatio: Double
    public let passed: Bool
    public let failures: [String]

    public init(
        caseID: String,
        category: EvalCategory,
        style: RefineStyle,
        input: String,
        expectedAction: EvalExpectedAction,
        actualAction: String,
        outputText: String,
        latencyMs: Int,
        wordChangeRatio: Double,
        passed: Bool,
        failures: [String]
    ) {
        self.caseID = caseID
        self.category = category
        self.style = style
        self.input = input
        self.expectedAction = expectedAction
        self.actualAction = actualAction
        self.outputText = outputText
        self.latencyMs = latencyMs
        self.wordChangeRatio = wordChangeRatio
        self.passed = passed
        self.failures = failures
    }
}

public struct EvalCategoryMetrics: Codable, Equatable, Sendable {
    public let category: EvalCategory
    public let total: Int
    public let passed: Int
    public let passRate: Double

    public init(category: EvalCategory, total: Int, passed: Int) {
        self.category = category
        self.total = total
        self.passed = passed
        self.passRate = total > 0 ? Double(passed) / Double(total) : 1.0
    }
}

public struct EvalRunSummary: Codable, Equatable, Sendable {
    public let modelLabel: String
    public let provider: String
    public let timestampISO8601: String
    public let totalCases: Int
    public let passedCases: Int
    public let overallPassRate: Double
    public let looksGoodTotal: Int
    public let falsePositives: Int
    public let falsePositiveRate: Double
    public let invariantTotal: Int
    public let invariantPassed: Int
    public let invariantPassRate: Double
    public let chinglishTotal: Int
    public let chinglishPassed: Int
    public let chinglishPassRate: Double
    public let antiChatTotal: Int
    public let antiChatPassed: Int
    public let antiChatPassRate: Double
    public let medianLatencyMs: Int
    public let p95LatencyMs: Int
    public let proactiveReady: Bool
    public let proactiveGateReason: String
    public let categoryBreakdown: [EvalCategoryMetrics]
    public let results: [EvalCaseResult]

    public init(
        modelLabel: String,
        provider: String,
        timestampISO8601: String,
        totalCases: Int,
        passedCases: Int,
        overallPassRate: Double,
        looksGoodTotal: Int,
        falsePositives: Int,
        falsePositiveRate: Double,
        invariantTotal: Int,
        invariantPassed: Int,
        invariantPassRate: Double,
        chinglishTotal: Int,
        chinglishPassed: Int,
        chinglishPassRate: Double,
        antiChatTotal: Int,
        antiChatPassed: Int,
        antiChatPassRate: Double,
        medianLatencyMs: Int,
        p95LatencyMs: Int,
        proactiveReady: Bool,
        proactiveGateReason: String,
        categoryBreakdown: [EvalCategoryMetrics],
        results: [EvalCaseResult]
    ) {
        self.modelLabel = modelLabel
        self.provider = provider
        self.timestampISO8601 = timestampISO8601
        self.totalCases = totalCases
        self.passedCases = passedCases
        self.overallPassRate = overallPassRate
        self.looksGoodTotal = looksGoodTotal
        self.falsePositives = falsePositives
        self.falsePositiveRate = falsePositiveRate
        self.invariantTotal = invariantTotal
        self.invariantPassed = invariantPassed
        self.invariantPassRate = invariantPassRate
        self.chinglishTotal = chinglishTotal
        self.chinglishPassed = chinglishPassed
        self.chinglishPassRate = chinglishPassRate
        self.antiChatTotal = antiChatTotal
        self.antiChatPassed = antiChatPassed
        self.antiChatPassRate = antiChatPassRate
        self.medianLatencyMs = medianLatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.proactiveReady = proactiveReady
        self.proactiveGateReason = proactiveGateReason
        self.categoryBreakdown = categoryBreakdown
        self.results = results
    }
}
