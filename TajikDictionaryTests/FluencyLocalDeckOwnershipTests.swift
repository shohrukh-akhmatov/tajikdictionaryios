import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class FluencyLocalDeckOwnershipTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: Int64, lang: String = "tg", meaning: String? = nil,
                     known: Bool = false, suspended: Bool = false, state: String = "REVIEW",
                     reps: Int = 3, stability: Double = 7, reviewed: Date? = nil) -> FluencyKnownRow {
        let model = FlashcardProgress(entryId: id, lang: lang, headword: "fixture \(id)",
            preview: meaning ?? "meaning \(id)", repetitions: reps, masteryStage: 2,
            stabilityDays: stability, lastReviewedAt: reviewed, isKnownSkipped: known,
            vocabState: state, isSuspended: suspended)
        return FluencyKnownRow(model)
    }

    func testKnownEvidenceAndCurrentModeOnly() {
        let past = now.addingTimeInterval(-100)
        XCTAssertTrue(row(1, known: true, state: "KNOWN", reps: 0, stability: 0).eligible(mode: .tjEn, now: now))
        XCTAssertTrue(row(2, reviewed: past).eligible(mode: .tjEn, now: now))
        XCTAssertTrue(row(3, state: "KNOWN", stability: 1, reviewed: past).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(4, lang: "ru", known: true, state: "KNOWN").eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(5, known: true, suspended: true, state: "KNOWN").eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(6, state: "KNOWN", stability: 1).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(7, stability: 6.99, reviewed: past).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(8, reviewed: now.addingTimeInterval(1)).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(9, stability: .nan, reviewed: past).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(10, meaning: "", reviewed: past).eligible(mode: .tjEn, now: now))
        XCTAssertFalse(row(0, known: true, state: "KNOWN").eligible(mode: .tjEn, now: now))
    }

    func testShortOrDuplicatePoolCannotInventNewWords() {
        let past = now.addingTimeInterval(-100)
        let seven = (1...7).map { row(Int64($0), reviewed: past) }
        XCTAssertTrue(FluencyLocalDeck.build(seven).isEmpty)
        let duplicate = seven + [row(7, reviewed: past), row(8, stability: 1, reviewed: past)]
        let eligible = FluencyLocalDeck.eligible(duplicate, mode: .tjEn, now: now)
        XCTAssertEqual(eligible.map(\.id), (1...6).map { Int64($0) })
        XCTAssertTrue(FluencyLocalDeck.build(eligible).isEmpty)
        let ambiguous = (1...8).map { row(Int64($0), meaning: "same \($0 % 3)", reviewed: past) }
        XCTAssertTrue(FluencyLocalDeck.build(ambiguous).isEmpty)
    }

    func testExactKnownDeckDistinctOptionsAndEachItemOnce() {
        let past = now.addingTimeInterval(-100)
        let rows = (1...8).map { row(Int64($0), reviewed: past) }
        // Pure deck fixture; production separately qualifies exact package
        // and mounted evidence before calling build.
        let built = FluencyLocalDeck.build(rows)
        XCTAssertEqual(built.count, 8)
        XCTAssertEqual(Set(built.map(\.id)), Set(rows.map(\.id)))
        for item in built {
            XCTAssertEqual(item.options.count, 4)
            XCTAssertEqual(Set(item.options).count, 4)
            XCTAssertTrue(item.optionRows.contains(item.source))
            XCTAssertTrue(item.optionRows.allSatisfy { rows.contains($0) })
        }
    }

    func testOneAcceptancePerQuestionNoSkipAndEarlyCompletion() {
        var attempts = FluencySprintAcceptedAttempts()
        let round = attempts.begin()
        XCTAssertTrue(attempts.accept(round: round, renderedQuestion: 0, currentQuestion: 0,
            remaining: 45, feedbackPending: false, validChoice: true))
        XCTAssertFalse(attempts.accept(round: round, renderedQuestion: 0, currentQuestion: 0,
            remaining: 44, feedbackPending: false, validChoice: true))
        XCTAssertFalse(attempts.accept(round: round, renderedQuestion: 2, currentQuestion: 2,
            remaining: 44, feedbackPending: false, validChoice: true))
        XCTAssertTrue(attempts.accept(round: round, renderedQuestion: 1, currentQuestion: 1,
            remaining: 44, feedbackPending: false, validChoice: true))
        XCTAssertNil(attempts.finish(round: round, remaining: 43))
        XCTAssertEqual(attempts.finish(round: round, remaining: 43, allAnswered: true), .answered)
        XCTAssertNil(attempts.finish(round: round, remaining: 0))
        let another = attempts.begin()
        XCTAssertFalse(attempts.accept(round: round, renderedQuestion: 0, currentQuestion: 0,
            remaining: 45, feedbackPending: false, validChoice: true))
        XCTAssertNil(attempts.finish(round: another, remaining: 45, allAnswered: true))
    }
}
