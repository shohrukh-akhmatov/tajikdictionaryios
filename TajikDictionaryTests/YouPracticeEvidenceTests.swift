import Foundation
import XCTest
@testable import TajikDictionary

final class YouPracticeEvidenceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 200)
    private let review = Date(timeIntervalSince1970: 100)

    private func row(_ id: Int64, language: String = "en", headword: String = "fixture",
                     marked: Bool = false, rawKnown: Bool = false, suspended: Bool = false, stage: Int = 0,
                     date: Date? = nil, form: Int = 0, recognition: Int = 0, context: Int = 0,
                     collocation: Int = 0, listening: Int = 0, production: Int = 0) -> YouPracticeEvidenceRow {
        .init(entryID: id, language: language, headword: headword, isSuspended: suspended,
              isMarkedKnown: marked, hasRawKnownState: rawKnown, reviewStage: stage, reviewedAt: date,
              form: form, recognition: recognition, context: context,
              collocation: collocation, listening: listening, production: production)
    }

    func testManualKnownAndHigherStageAloneDoNotInventRecordedSkills() {
        let values = [
            row(1, marked: true, stage: 4, date: review),
            row(2, stage: 4, date: review),
            row(3, date: review, recognition: 1),
            row(4, stage: 4, date: review, production: 1),
            row(5, stage: 4, production: 5),
            row(6, marked: true, stage: 4, date: review, listening: 2),
            row(7, stage: 2, date: review, form: 1, context: 1, collocation: 1, production: 1),
            row(8, suspended: true, stage: 4, date: review, production: 1),
            row(9, stage: 4, date: review, production: -1)
        ]
        let result = YouPracticeEvidence.compute(values, now: now)
        XCTAssertEqual(result.markedKnown, 2)
        XCTAssertEqual(result.reviewed, 5)
        XCTAssertEqual(result.higherReviewStage, 1)
        XCTAssertEqual(result.form, 1)
        XCTAssertEqual(result.recognition, 1)
        XCTAssertEqual(result.context, 1)
        XCTAssertEqual(result.collocation, 1)
        XCTAssertEqual(result.listening, 1)
        XCTAssertEqual(result.production, 3)
        XCTAssertEqual(result.milestoneWords, 1)
    }

    func testDuplicateBeforeValidityAndInvalidOrFutureEvidenceCannotUnlockGoals() {
        let values = [
            row(42, stage: 4, date: review, production: 1),
            row(42, headword: " ", stage: 4, date: review, production: 1),
            row(0, stage: 4, date: review, production: 1),
            row(1, language: "invalid", stage: 4, date: review, production: 1),
            row(2, headword: "", stage: 4, date: review, production: 1),
            row(3, stage: 4, date: Date(timeIntervalSince1970: 201), production: 1),
            row(4, stage: 4, date: Date(timeIntervalSince1970: -1), production: 1),
            row(43, date: review, recognition: 1)
        ]
        let result = YouPracticeEvidence.compute(values, now: now)
        XCTAssertEqual(result.reviewed, 1)
        XCTAssertEqual(result.recognition, 1)
        XCTAssertEqual(result.production, 0)
        XCTAssertEqual(result.higherReviewStage, 0)
        XCTAssertEqual(result.milestoneWords, 0)
    }

    func testRawKnownStateCannotBecomeActiveMasteryOrImplicitSelfMark() {
        let evidence = YouPracticeEvidence.compute([
            row(1, rawKnown: true, stage: 4, date: review, production: 1),
            row(2, marked: true, rawKnown: true, stage: 4, date: review, production: 1),
            row(3, stage: 4, date: review, production: 1)
        ], now: now)
        XCTAssertEqual(evidence.markedKnown, 1) // Only an actual manual marker.
        XCTAssertEqual(evidence.reviewed, 3) // Prior recorded activity remains.
        XCTAssertEqual(evidence.production, 3)
        XCTAssertEqual(evidence.higherReviewStage, 1)
        XCTAssertEqual(evidence.milestoneWords, 1)
    }

    func testAbsentSkillDetailIsZeroRecordedEvidenceNotProficiency() {
        let result = YouPracticeEvidence.compute([
            row(1, marked: true), row(2, stage: 4, date: review)
        ], now: now)
        XCTAssertEqual(result.markedKnown, 1)
        XCTAssertEqual(result.reviewed, 0)
        XCTAssertEqual(result.higherReviewStage, 0)
        XCTAssertEqual(result.milestoneWords, 0)
    }
}
