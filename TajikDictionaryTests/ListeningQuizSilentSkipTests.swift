import Foundation
import SwiftUI
import XCTest
@testable import TajikDictionary

final class ListeningQuizSilentSkipTests: XCTestCase {
    func testFirstSkipAdvancesExactlyOnce() {
        var visit = ListeningQuizSkipVisit()
        let first = visit.receipt
        XCTAssertEqual(visit.takeSkip(receipt: first, index: 0, count: 3, isSubmitted: false), .next(1))
        XCTAssertNotEqual(visit.receipt, first)
        XCTAssertNil(visit.takeSkip(receipt: first, index: 1, count: 3, isSubmitted: false))
    }

    @MainActor
    func testRetainedTextBindingCannotWriteAfterSkip() {
        var visit = ListeningQuizSkipVisit()
        var answer = ""
        var submitted = false

        func answerBinding(for receipt: UUID) -> Binding<String> {
            ListeningQuizSkipVisit.answerBinding(
                ownsAction: { visit.receipt == receipt },
                isSubmitted: { submitted },
                read: { answer },
                write: { answer = $0 }
            )
        }

        let first = visit.receipt
        let oldField = answerBinding(for: first)
        oldField.wrappedValue = "first draft"
        XCTAssertEqual(oldField.wrappedValue, "first draft")
        XCTAssertEqual(visit.takeSkip(receipt: first, index: 0, count: 2, isSubmitted: false), .next(1))
        answer = "" // The mounted skip clears old input before advancing.
        oldField.wrappedValue = "late composition"
        XCTAssertEqual(answer, "")
        XCTAssertEqual(oldField.wrappedValue, "")

        let nextField = answerBinding(for: visit.receipt)
        nextField.wrappedValue = "new answer"
        oldField.wrappedValue = "late blur"
        XCTAssertEqual(nextField.wrappedValue, "new answer")
        XCTAssertEqual(oldField.wrappedValue, "")

        submitted = true
        nextField.wrappedValue = "late committed input"
        XCTAssertEqual(nextField.wrappedValue, "new answer")
    }

    func testLastSkipDismissesExactlyOnce() {
        var visit = ListeningQuizSkipVisit()
        let final = visit.receipt
        XCTAssertEqual(visit.takeSkip(receipt: final, index: 1, count: 2, isSubmitted: false), .dismiss)
        XCTAssertNil(visit.takeSkip(receipt: final, index: 1, count: 2, isSubmitted: false))
    }

    func testOldActionDoesNotRegainAuthorityWhenSameIndexReturns() {
        var visit = ListeningQuizSkipVisit()
        let beforeLeaving = visit.receipt
        visit.invalidate()
        visit.invalidate()
        XCTAssertNil(visit.takeSkip(receipt: beforeLeaving, index: 0, count: 2, isSubmitted: false))
        let remounted = visit.receipt
        XCTAssertEqual(visit.takeSkip(receipt: remounted, index: 0, count: 2, isSubmitted: false), .next(1))
    }

    func testRealSubmissionCannotBeSkippedAndKeepsCorrectionReceipt() {
        var visit = ListeningQuizSkipVisit()
        let submitted = visit.receipt
        XCTAssertNil(visit.takeSkip(receipt: submitted, index: 0, count: 2, isSubmitted: true))
        XCTAssertEqual(visit.receipt, submitted)
    }

    func testInvalidIndicesDoNotConsumeAuthority() {
        var visit = ListeningQuizSkipVisit()
        let receipt = visit.receipt
        XCTAssertNil(visit.takeSkip(receipt: receipt, index: -1, count: 2, isSubmitted: false))
        XCTAssertNil(visit.takeSkip(receipt: receipt, index: 0, count: 0, isSubmitted: false))
        XCTAssertNil(visit.takeSkip(receipt: receipt, index: 0, count: -1, isSubmitted: false))
        XCTAssertNil(visit.takeSkip(receipt: receipt, index: 2, count: 2, isSubmitted: false))
        XCTAssertEqual(visit.receipt, receipt)
    }
}
