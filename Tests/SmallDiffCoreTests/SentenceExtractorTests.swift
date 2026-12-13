import XCTest
@testable import SmallDiffCore

final class SentenceExtractorTests: XCTestCase {
    func testExtractsMiddleSentence() {
        let text = "First sentence. I will probally miss standup today. Third sentence."
        // Caret inside "probally"
        let offset = (text as NSString).range(of: "probally").location + 3
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offset)
        XCTAssertEqual(extracted?.text, "I will probally miss standup today.")
        XCTAssertEqual(extracted?.locationUTF16, 16)
        XCTAssertEqual(extracted?.lengthUTF16, 35)
    }

    func testExtractsSentenceWhenCaretRightAfterPeriodOrTrailingSpace() {
        let text = "Please help me review this PR when you are convenient. "
        let extractedAtEnd = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: (text as NSString).length)
        XCTAssertEqual(extractedAtEnd?.text, "Please help me review this PR when you are convenient.")

        let afterPeriod = (text as NSString).length - 1
        let extractedAfterDot = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: afterPeriod)
        XCTAssertEqual(extractedAfterDot?.text, "Please help me review this PR when you are convenient.")
    }

    func testDoesNotSplitDecimalsVersionNumbersOrURLs() {
        let text = "Check https://status.example.com/v2 for v0.2.0 latency of 3.14ms, e.g. p99."
        let offset = (text as NSString).range(of: "3.14ms").location + 2
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offset)
        XCTAssertEqual(extracted?.text, text)
    }

    func testRespectsNewlineParagraphBoundaries() {
        let text = "First line.\nSecond line with typo.\nThird line."
        let offset = (text as NSString).range(of: "typo").location
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offset)
        XCTAssertEqual(extracted?.text, "Second line with typo.")
    }

    func testBlankLineReturnsNilInsteadOfJumpingToPreviousParagraph() {
        let text = "First paragraph.\n\n"
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: (text as NSString).length)
        XCTAssertNil(extracted)
    }

    func testPunctuationOnlyReturnsNil() {
        XCTAssertNil(SentenceExtractor.extractSentence(in: "...", caretUTF16Offset: 2))
        XCTAssertNil(SentenceExtractor.extractSentence(in: "   ", caretUTF16Offset: 1))
    }

    func testUTF16OffsetsWithEmojiMatchNSStringRange() {
        let text = "Heads up 👋 I'll probally be late. Next line."
        let ns = text as NSString
        let offset = ns.range(of: "probally").location
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offset)
        XCTAssertNotNil(extracted)
        if let extracted {
            let sliced = ns.substring(with: NSRange(location: extracted.locationUTF16, length: extracted.lengthUTF16))
            XCTAssertEqual(sliced, "Heads up 👋 I'll probally be late.")
        }
    }

    func testIndentedLineGrabsSentenceInsteadOfReturningNil() {
        let text = "First line.\n   Second line with typo."
        let caretInIndent = (text as NSString).range(of: "\n").location + 2
        let extracted = SentenceExtractor.extractSentence(in: text, caretUTF16Offset: caretInIndent)
        XCTAssertEqual(extracted?.text, "Second line with typo.")
    }

    func testClosingQuotesAndParenthesesDoNotMergeSentences() {
        let quoted = #"He said "hello." Next sentence."#
        let offsetFirst = (quoted as NSString).range(of: "hello").location
        XCTAssertEqual(SentenceExtractor.extractSentence(in: quoted, caretUTF16Offset: offsetFirst)?.text, #"He said "hello.""#)

        let offsetSecond = (quoted as NSString).range(of: "Next").location
        XCTAssertEqual(SentenceExtractor.extractSentence(in: quoted, caretUTF16Offset: offsetSecond)?.text, "Next sentence.")

        let parens = "Fix this (see docs.) Next item."
        let offsetParens = (parens as NSString).range(of: "docs").location
        XCTAssertEqual(SentenceExtractor.extractSentence(in: parens, caretUTF16Offset: offsetParens)?.text, "Fix this (see docs.)")
    }

    func testMultiPunctuationStaysAttachedToSentence() {
        let text = "Wait what?! Really!!!"
        let offsetFirst = (text as NSString).range(of: "what").location
        XCTAssertEqual(SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offsetFirst)?.text, "Wait what?!")

        let offsetSecond = (text as NSString).range(of: "Really").location
        XCTAssertEqual(SentenceExtractor.extractSentence(in: text, caretUTF16Offset: offsetSecond)?.text, "Really!!!")
    }
}
