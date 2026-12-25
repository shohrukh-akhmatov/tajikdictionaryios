import XCTest
@testable import TajikDictionary

final class GrammarExerciseAnalysisAdmissionTests: XCTestCase {
    func testUTF8BoundaryForExactUnmodifiedDrafts() {
        let ascii = String(repeating: "a", count: 4000)
        let tajik = String(repeating: "ӣ", count: 2000)
        let emoji = String(repeating: "🙂", count: 1000)
        for text in [ascii, tajik, emoji] {
            XCTAssertEqual(text.utf8.count, 4000)
            XCTAssertTrue(GrammarExerciseAnswerInput.fitsSubmitted(text))
            XCTAssertFalse(GrammarExerciseAnswerInput.fitsSubmitted(text + "x"))
        }
        let huge = String(repeating: " ", count: 100_000)
        let before = huge
        XCTAssertFalse(GrammarExerciseAnswerInput.fitsAnalysis(type: .freeWrite, text: huge,
            blanks: [], matches: [:]))
        XCTAssertEqual(huge, before)
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsAnalysis(type: .errorCorrection,
            text: "Dilnoza is an engineer in Tashkent.", blanks: [], matches: [:]))
    }

    func testAllGapBlanksShareOneBudgetIncludingSeparatorsAndRawWhitespace() {
        let left = String(repeating: "a", count: 1998)
        let right = String(repeating: "б", count: 999) + "x"
        XCTAssertEqual([left, right].joined(separator: " | ").utf8.count, 4000)
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsAnalysis(type: .gapFill, text: "",
            blanks: [left, right], matches: [:]))
        XCTAssertFalse(GrammarExerciseAnswerInput.fitsAnalysis(type: .gapFill, text: "",
            blanks: [left, right + " "], matches: [:]))
        XCTAssertFalse(GrammarExerciseAnswerInput.fitsAnalysis(type: .gapFill, text: "",
            blanks: [String(repeating: "x", count: 4000), ""], matches: [:]))
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsAnalysis(type: .gapFill, text: "",
            blanks: ["", "", "", ""], matches: [:]))
    }

    func testMatchingAggregateIncludesExactPairAndJoinSeparators() {
        let value = String(repeating: "x", count: 1994)
        let pairs = ["a": value, "b": value]
        let joined = pairs.keys.sorted().map { "\($0) -> \(pairs[$0] ?? "")" }.joined(separator: "; ")
        XCTAssertEqual(joined.utf8.count, 4000)
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsAnalysis(type: .match, text: "",
            blanks: [], matches: pairs))
        XCTAssertFalse(GrammarExerciseAnswerInput.fitsAnalysis(type: .match, text: "",
            blanks: [], matches: ["a": value + "x", "b": value]))
    }

    func testDiagnosticRetainsExactBoundedSubmittedTextAndOnlyKnownConfidence() throws {
        let answer = String(repeating: "ӣ", count: 2000)
        XCTAssertEqual(GrammarExerciseAnswerInput.diagnosticActualText(submitted: answer, confidence: nil), answer)
        for confidence in ["certain", "unsure", "guessed"] {
            let actual = try XCTUnwrap(GrammarExerciseAnswerInput.diagnosticActualText(submitted: answer,
                confidence: confidence))
            XCTAssertEqual(actual, "\(answer) [\(confidence)]")
            XCTAssertLessThanOrEqual(actual.utf8.count, GrammarExerciseAnswerInput.maxDiagnosticBytes)
            XCTAssertTrue(GrammarExerciseAnswerInput.fitsDiagnostic(actual))
        }
        XCTAssertNil(GrammarExerciseAnswerInput.diagnosticActualText(submitted: answer + "x", confidence: nil))
        XCTAssertNil(GrammarExerciseAnswerInput.diagnosticActualText(submitted: answer, confidence: "unknown"))
        XCTAssertFalse(GrammarExerciseAnswerInput.fitsDiagnostic(String(repeating: "x", count: 4011)))
    }

    func testLongApprovedStyleWritingRemainsEligibleForAnalysis() {
        // Generous relative to the current course's 90-word maximum requirement.
        let text = Array(repeating: "practical", count: 95).joined(separator: " ")
        XCTAssertGreaterThanOrEqual(text.split(separator: " ").count, 90)
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsAnalysis(type: .freeWrite, text: text,
            blanks: [], matches: [:]))
        XCTAssertTrue(GrammarExerciseAnswerInput.fitsSubmitted(text))
    }
}
