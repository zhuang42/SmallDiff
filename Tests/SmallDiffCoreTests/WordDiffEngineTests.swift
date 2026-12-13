import XCTest
@testable import SmallDiffCore

final class WordDiffEngineTests: XCTestCase {
    func testPRDExampleSpellingFix() {
        let original = "I’ll probally miss standup today."
        let revised = "I’ll probably miss standup today."
        let segments = WordDiffEngine.diff(original: original, revised: revised)

        assertLossless(segments: segments, original: original, revised: revised)
        XCTAssertTrue(segments.contains { $0.operation == .delete && $0.text == "probally" })
        XCTAssertTrue(segments.contains { $0.operation == .insert && $0.text == "probably" })
        XCTAssertTrue(segments.contains { $0.operation == .equal && $0.text.contains("I’ll ") })
    }

    func testPRDExamplePreservesCodeIdentifierAndNumber() {
        let original = "Can you explain me why retry_count is 3?"
        let revised = "Can you explain to me why retry_count is 3?"
        let segments = WordDiffEngine.diff(original: original, revised: revised)

        assertLossless(segments: segments, original: original, revised: revised)
        XCTAssertFalse(segments.contains { $0.operation == .delete })
        XCTAssertTrue(segments.contains { $0.operation == .insert && $0.text.contains("to") })
        XCTAssertTrue(segments.contains { $0.operation == .equal && $0.text.contains("retry_count is 3?") })
    }

    func testPreservesNewlinesAndURLsAsAtomicTokens() {
        let original = "Check https://example.com/docs?v=1.\nWe probally need 2 retries."
        let revised = "Check https://example.com/docs?v=1.\nWe probably need 2 retries."
        let tokens = WordDiffEngine.tokenize(original)

        XCTAssertTrue(tokens.contains("https://example.com/docs?v=1"))
        XCTAssertTrue(tokens.contains("\n"))

        let segments = WordDiffEngine.diff(original: original, revised: revised)
        assertLossless(segments: segments, original: original, revised: revised)
        XCTAssertTrue(segments.contains { $0.operation == .equal && $0.text.contains("https://example.com/docs?v=1.\n") })
    }

    func testIdenticalTextReturnsSingleEqualSegment() {
        let text = "I might need another day."
        let segments = WordDiffEngine.diff(original: text, revised: text)
        XCTAssertEqual(segments, [DiffSegment(id: 0, operation: .equal, text: text)])
    }

    private func assertLossless(
        segments: [DiffSegment],
        original: String,
        revised: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reconstructedOriginal = segments.filter { $0.operation != .insert }.map(\.text).joined()
        let reconstructedRevised = segments.filter { $0.operation != .delete }.map(\.text).joined()
        XCTAssertEqual(reconstructedOriginal, original, file: file, line: line)
        XCTAssertEqual(reconstructedRevised, revised, file: file, line: line)
    }
}
