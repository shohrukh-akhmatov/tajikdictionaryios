import XCTest
@testable import TajikDictionary

final class WordGameTypingAdmissionTests: XCTestCase {
    func testUTF8ByteBoundaryAndShorteningPreserveOriginalText() {
        let ascii = String(repeating: "a", count: 4_000)
        let cyrillic = String(repeating: "а", count: 2_000)
        let emoji = String(repeating: "🙂", count: 1_000)
        for exact in [ascii, cyrillic, emoji] {
            XCTAssertTrue(WordGameTypingAdmission.fits(exact))
            XCTAssertEqual(WordGameTypingAdmission.submittedText(exact), exact)
            let oversized = exact + "a"
            XCTAssertFalse(WordGameTypingAdmission.fits(oversized))
            XCTAssertNil(WordGameTypingAdmission.submittedText(oversized))
            XCTAssertEqual(WordGameTypingAdmission.clozeEcho(oversized), "_____")
            XCTAssertEqual(WordGameTypingAdmission.submittedText(String(oversized.dropLast())), exact)
        }
        XCTAssertNil(WordGameTypingAdmission.submittedText(String(repeating: " ", count: 4_001) + "a"))
        XCTAssertNil(WordGameTypingAdmission.submittedText("  \n\t "))
        XCTAssertEqual(WordGameTypingAdmission.submittedText("  apple "), "apple")
        XCTAssertEqual(WordGameTypingAdmission.clozeEcho("apple"), "apple")
        XCTAssertEqual(WordGameTypingAdmission.clozeEcho(""), "_____")
    }

    func testLongAdmittedAnswersDoNotRequireDetailedTextNodeDiff() {
        let limit = String(repeating: "а", count: 128)
        XCTAssertTrue(WordGameTypingAdmission.shouldRenderDetailedDiff(limit, correct: limit))
        XCTAssertFalse(WordGameTypingAdmission.shouldRenderDetailedDiff(limit + "а", correct: "a"))
        XCTAssertFalse(WordGameTypingAdmission.shouldRenderDetailedDiff("a", correct: limit + "а"))
        XCTAssertTrue(WordGameTypingAdmission.fits(limit + "а"))
    }

    func testLocalPracticeRejectsOversizedWithoutFeedbackOrAdvanceThenAcceptsShortenedAnswer() throws {
        let card = WordCardCandidate(entryId: 1, language: .tajik, headword: "fixture", preview: "apple",
            pos: nil, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        let item = GameRoundItem(card: card, challengeKind: .typing, choices: ["apple", "book", "water"],
            tiles: ["apple"], clozeSentence: nil, isNewWord: true,
            targetAnswer: "apple", buildTarget: "apple", acceptedAnswers: ["apple"])
        var practice = WordGameLocalPracticeState(items: [item])
        let step = try XCTUnwrap(practice.step)
        XCTAssertFalse(practice.answer(String(repeating: "й", count: 2_001), step: step, authorized: true))
        XCTAssertNil(practice.feedback)
        XCTAssertEqual(practice.step, step)
        XCTAssertEqual(practice.current, item)
        XCTAssertTrue(practice.answer("  apple ", step: step, authorized: true))
        XCTAssertEqual(practice.feedback, .correct)
        XCTAssertTrue(practice.advance(step: step, authorized: true))
        XCTAssertNil(practice.current)
    }
}
