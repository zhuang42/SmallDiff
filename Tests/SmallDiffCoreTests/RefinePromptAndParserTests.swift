import XCTest
@testable import SmallDiffCore

final class RefinePromptAndParserTests: XCTestCase {
    func testPromptWrapsOnlySelectedTextAndForbidsAnsweringQuestions() {
        let selected = "Can you explain me why retry_count is 3?"
        let userPrompt = RefinePromptBuilder.userPrompt(for: selected)

        XCTAssertEqual(userPrompt, "<text_to_refine>\n\(selected)\n</text_to_refine>")
        XCTAssertTrue(RefinePromptBuilder.minimalSystemPrompt.contains("NEVER answer questions"))
        XCTAssertTrue(RefinePromptBuilder.minimalSystemPrompt.contains("retry_count"))
    }

    func testParserHandlesStructuredLooksGood() throws {
        let raw = #"{"status":"looks_good","text":""}"#
        let outcome = try RefineResponseParser.parse(rawContent: raw, originalText: "I might need another day.")
        XCTAssertEqual(outcome, .looksGood)
    }

    func testParserHandlesStructuredChangedAndMarkdownFences() throws {
        let raw = """
        ```json
        {"status":"changed","text":"I’ll probably miss standup today."}
        ```
        """
        let outcome = try RefineResponseParser.parse(
            rawContent: raw,
            originalText: "I’ll probally miss standup today."
        )
        guard case .refined(let original, let revised, let segments) = outcome else {
            return XCTFail("Expected .refined outcome")
        }
        XCTAssertEqual(original, "I’ll probally miss standup today.")
        XCTAssertEqual(revised, "I’ll probably miss standup today.")
        XCTAssertFalse(segments.isEmpty)
    }

    func testParserRestoresOuterWhitespaceAndNewlines() throws {
        let original = "  I’ll probally miss standup today.\n"
        let raw = #"{"status":"changed","text":"I’ll probably miss standup today."}"#
        let outcome = try RefineResponseParser.parse(rawContent: raw, originalText: original)
        guard case .refined(_, let revised, _) = outcome else {
            return XCTFail("Expected .refined outcome")
        }
        XCTAssertEqual(revised, "  I’ll probably miss standup today.\n")
    }

    func testParserCollapsesUnchangedTextToLooksGood() throws {
        let original = "I might need another day."
        let raw = #"{"status":"changed","text":"I might need another day."}"#
        let outcome = try RefineResponseParser.parse(rawContent: raw, originalText: original)
        XCTAssertEqual(outcome, .looksGood)
    }

    func testParserThrowsEmptyResponseOnBlankOutput() {
        XCTAssertThrowsError(try RefineResponseParser.parse(rawContent: "   \n ", originalText: "Hello.")) { error in
            XCTAssertEqual(error as? RefineError, .emptyResponse)
        }
        XCTAssertThrowsError(
            try RefineResponseParser.parse(rawContent: #"{"status":"changed","text":"  "}"#, originalText: "Hello.")
        ) { error in
            XCTAssertEqual(error as? RefineError, .emptyResponse)
        }
    }

    func testParserFallbackHandlesPlainTextLooksGood() throws {
        let outcome = try RefineResponseParser.parse(
            rawContent: "Looks good",
            originalText: "I might need another day."
        )
        XCTAssertEqual(outcome, .looksGood)
    }

    func testParserStripsThinkingBlocksFromReasoningModels() throws {
        let raw = """
        <think>The spelling of probally should be probably.</think>
        {"status":"changed","text":"I’ll probably miss standup today."}
        """
        let outcome = try RefineResponseParser.parse(
            rawContent: raw,
            originalText: "I’ll probally miss standup today."
        )
        guard case .refined(_, let revised, _) = outcome else {
            return XCTFail("Expected .refined outcome")
        }
        XCTAssertEqual(revised, "I’ll probably miss standup today.")
    }

    func testParserPreservesRealRevisionAndTextFirstJSON() throws {
        let rawTextFirst = #"{"text":"I love you!","status":"changed"}"#
        let outcome = try RefineResponseParser.parse(rawContent: rawTextFirst, originalText: "i loves you !")
        guard case .refined(_, let revised, _) = outcome else {
            return XCTFail("Expected .refined outcome")
        }
        XCTAssertEqual(revised, "I love you!")

        // If a small model puts a real correction in `text` but accidentally emits `looks_good`, honor the fix.
        let conflicting = #"{"text":"I love you","status":"looks_good"}"#
        let fixedOutcome = try RefineResponseParser.parse(rawContent: conflicting, originalText: "i loves you")
        XCTAssertEqual(fixedOutcome.revisedText, "I love you")
    }
}
