import XCTest
@testable import TajikDictionary

final class FluencySprintZeroOnlyTests: XCTestCase {
    func testUnansweredTimeoutSettlesNeutralExactlyOnce() {
        var run = FluencySprintAcceptedAttempts()
        let round = run.begin()
        XCTAssertNil(run.finish(round: round, remaining: 1))
        XCTAssertEqual(run.finish(round: round, remaining: 0), .noAnswers)
        XCTAssertEqual(run.count, 0)
        XCTAssertNil(run.finish(round: round, remaining: 0))
        XCTAssertFalse(run.accept(round: round, renderedQuestion: 0, currentQuestion: 0,
                                  remaining: 0, feedbackPending: false, validChoice: true))
    }

    func testAcceptedWrongOptionStillOpensExistingAnsweredPath() {
        var run = FluencySprintAcceptedAttempts()
        let round = run.begin()
        let displayedCorrect = "one"
        let selected = "two"
        XCTAssertNotEqual(selected, displayedCorrect)
        XCTAssertTrue(run.accept(round: round, renderedQuestion: 0, currentQuestion: 0,
                                 remaining: 1, feedbackPending: false,
                                 validChoice: [displayedCorrect, selected].contains(selected)))
        XCTAssertEqual(run.finish(round: round, remaining: 0), .answered)
        XCTAssertEqual(run.count, 1)
    }

    func testOutdatedQuestionFeedbackAndInvalidChoiceDoNotCount() {
        var run = FluencySprintAcceptedAttempts()
        let round = run.begin()
        XCTAssertFalse(run.accept(round: round, renderedQuestion: 1, currentQuestion: 2,
                                  remaining: 2, feedbackPending: false, validChoice: true))
        XCTAssertFalse(run.accept(round: round, renderedQuestion: 2, currentQuestion: 2,
                                  remaining: 2, feedbackPending: true, validChoice: true))
        XCTAssertFalse(run.accept(round: round, renderedQuestion: 2, currentQuestion: 2,
                                  remaining: 2, feedbackPending: false, validChoice: false))
        XCTAssertEqual(run.finish(round: round, remaining: 0), .noAnswers)
    }

    func testRetiredTimerAndOldButtonCannotAffectExplicitRetry() {
        var run = FluencySprintAcceptedAttempts()
        let old = run.begin()
        XCTAssertEqual(run.finish(round: old, remaining: 0), .noAnswers)
        let retry = run.begin()
        XCTAssertFalse(run.isActive(old))
        XCTAssertNil(run.finish(round: old, remaining: 0))
        XCTAssertFalse(run.accept(round: old, renderedQuestion: 0, currentQuestion: 0,
                                  remaining: 45, feedbackPending: false, validChoice: true))
        XCTAssertTrue(run.isActive(retry))
        run.retire()
        XCTAssertNil(run.finish(round: retry, remaining: 0))
        XCTAssertEqual(run.count, 0)
    }
}
