import XCTest
@testable import TajikDictionary

final class WordGameAnswerReportPresentationTests: XCTestCase {
    func testUnavailableOnlyForCurrentAdultCompletedAnswer() {
        XCTAssertTrue(WordGameAnswerReportPresentation.showsUnavailable(
            kind: .adult, current: true, hasAttempt: true, answering: false))
        XCTAssertFalse(WordGameAnswerReportPresentation.showsUnavailable(
            kind: .child, current: true, hasAttempt: true, answering: false))
        XCTAssertFalse(WordGameAnswerReportPresentation.showsUnavailable(
            kind: nil, current: true, hasAttempt: true, answering: false))
        XCTAssertFalse(WordGameAnswerReportPresentation.showsUnavailable(
            kind: .adult, current: false, hasAttempt: true, answering: false))
        XCTAssertFalse(WordGameAnswerReportPresentation.showsUnavailable(
            kind: .adult, current: true, hasAttempt: false, answering: false))
        XCTAssertFalse(WordGameAnswerReportPresentation.showsUnavailable(
            kind: .adult, current: true, hasAttempt: true, answering: true))
    }
}
