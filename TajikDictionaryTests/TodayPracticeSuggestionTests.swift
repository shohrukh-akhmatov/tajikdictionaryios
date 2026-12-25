import Foundation
import XCTest
@testable import TajikDictionary

final class TodayPracticeSuggestionTests: XCTestCase {
    private typealias Row = TodayPriorityProjection.Row
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: Int64, lang: String = "tg", headword: String = "fixture",
                     preview: String = "meaning", suspended: Bool = false, known: Bool = false,
                     reviewed: Bool = true, stability: Double = 2) -> Row {
        .init(progress: .init(entryId: id, masteryStage: 1, stabilityDays: stability,
            repetitions: 1, lastReviewedAt: reviewed ? now.addingTimeInterval(-1000) : nil,
            nextReviewAt: now.addingTimeInterval(-1)), lang: lang, headword: headword,
            preview: preview, suspended: suspended, markedKnown: known)
    }

    private func candidate(_ id: Int64, language: Language = .tajik,
                           headword: String = "fixture", preview: String = "meaning") -> WordCardCandidate {
        .init(entryId: id, language: language, headword: headword, preview: preview,
            pos: nil, frequency: 0, topic: nil, exampleTg: nil, examplePartner: nil)
    }

    func testExistingPriorityFiltersOtherDirectionsSuspendedUnreviewedAndInvalidRows() {
        let valid = row(9)
        let rows = [valid, row(1, lang: "en"), row(2, suspended: true), row(3, known: true),
                    row(4, reviewed: false), row(5, stability: .nan), row(6, preview: " ")]
        XCTAssertEqual(TodayPriorityProjection.eligible(rows, base: .tajik, now: now), [valid])
        let offers = TodayPriorityProjection.offers(rows: rows, logs: [], base: .tajik,
            dailyGoal: 5, dueLimit: 5, now: now)
        XCTAssertNil(offers.comeback)
        XCTAssertEqual(offers.due, [valid])
        // Duplicate across a different base still makes the actual mounted
        // progress collection ambiguous.
        XCTAssertTrue(TodayPriorityProjection.eligible([valid, row(9, lang: "en")],
            base: .tajik, now: now).isEmpty)
    }

    func testComebackWithNoQualifiedCardsOffersOnlyOrdinaryPractice() {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let old = DailyStudySnapshot(dateKey: formatter.string(from: now.addingTimeInterval(-7 * 86_400)),
            wordsReviewed: 1, wordsLearned: 1, xpEarned: 10, roundsCompleted: 1)
        let offers = TodayPriorityProjection.offers(rows: [row(1, suspended: true)], logs: [old],
            base: .tajik, dailyGoal: 5, dueLimit: 5, now: now)
        XCTAssertNotNil(offers.comeback)
        XCTAssertTrue(offers.comeback?.isEmpty == true)
        XCTAssertTrue(offers.due.isEmpty)
    }

    func testRepositoryQualificationRequiresExactCurrentStoredIdentityAndCompleteSet() {
        let a = row(1), b = row(2)
        let requested = [a, b]
        func qualifies(_ current: [Row], _ candidates: [WordCardCandidate]) -> Bool {
            TodayPriorityProjection.qualifies(requested: requested, current: current, candidates: candidates)
        }
        XCTAssertTrue(qualifies(requested, [candidate(2), candidate(1)]))
        XCTAssertFalse(qualifies([a], [candidate(1), candidate(2)]))
        XCTAssertFalse(qualifies([b, a], [candidate(1), candidate(2)]))
        XCTAssertFalse(qualifies(requested, [candidate(1)]))
        XCTAssertFalse(qualifies(requested, [candidate(1), candidate(1)]))
        XCTAssertFalse(qualifies(requested, [candidate(1), candidate(2, preview: "other meaning")]))
        XCTAssertFalse(qualifies(requested, [candidate(1), candidate(2, language: .english)]))
        XCTAssertFalse(TodayPriorityProjection.qualifies(requested: [], current: [], candidates: []))
        XCTAssertFalse(TodayPriorityProjection.qualifies(requested: [a, a], current: [a, a],
            candidates: [candidate(1), candidate(2)]))
        XCTAssertFalse(TodayPriorityProjection.qualifies(requested: [row(3, headword: "é")],
            current: [row(3, headword: "é")], candidates: [candidate(3, headword: "e\\u{0301}")]))
    }

    func testNewLookupDiscoveryIsCurrentBaseOnlyAndNeverAnExistingPrioritySet() {
        let history: [(entryId: Int64, lang: String, lookupCount: Int)] =
            [(1, "tg", 4), (2, "en", 6), (3, "tg", 5), (4, "tg", 1)]
        XCTAssertEqual(TodayPriorityProjection.lookupSuggestions(history: history, base: .tajik,
            existingFlashcardIDs: [3], autoLearnAll: false), [1])
        XCTAssertEqual(TodayPriorityProjection.lookupSuggestions(history: history, base: .tajik,
            existingFlashcardIDs: [3], autoLearnAll: true), [1, 4])
        XCTAssertTrue(TodayPriorityProjection.lookupSuggestions(history: history + [(1, "en", 4)],
            base: .tajik, existingFlashcardIDs: [], autoLearnAll: true).isEmpty)
    }
}
