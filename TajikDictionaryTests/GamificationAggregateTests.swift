import Foundation
import XCTest
@testable import TajikDictionary

final class GamificationAggregateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(secondsFromGMT: 0)!
        return result
    }

    private func log(_ offset: Int, reviewed: Int = 3, learned: Int = 1,
                     xp: Int = 10, rounds: Int = 1, seconds: Int = 10,
                     correct: Int = 2) -> DailyStudySnapshot {
        let date = calendar.date(byAdding: .day, value: offset, to: now)!
        return .init(dateKey: WordGameEngine.dateKey(for: date, calendar: calendar),
                     wordsReviewed: reviewed, wordsLearned: learned, xpEarned: xp,
                     roundsCompleted: rounds, studySeconds: seconds, correctReviews: correct)
    }

    private func summary(_ rows: [DailyStudySnapshot], baseline: Int = 0,
                         lexicon: LexiconStats = .fallback) -> GamificationSummary? {
        WordGameEngine.computeSummary(progress: [], logs: rows, dailyGoal: 5,
            lexiconStats: lexicon, placementBaselineWords: baseline, now: now, calendar: calendar)
    }

    func testValidAndEmptyRowsPreserveExactSummary() throws {
        let normal = try XCTUnwrap(summary([log(-1), log(0)]))
        XCTAssertEqual(normal.totalXp, 20)
        XCTAssertEqual(normal.totalStudySeconds, 20)
        XCTAssertEqual(normal.totalReviews, 6)
        XCTAssertEqual(normal.overallAccuracyPercent, 67)
        XCTAssertEqual(normal.currentStreakDays, 2)
        XCTAssertEqual(normal.todayReviewed, 3)
        XCTAssertEqual(normal.recent7Days.last?.wordsReviewed, 3)
        XCTAssertEqual(WordGameEngine.checkedCompletedRounds(logs: [log(-1), log(0)]), 2)
        XCTAssertEqual(try XCTUnwrap(summary([])).totalReviews, 0)
        XCTAssertEqual(WordGameEngine.checkedCompletedRounds(logs: []), 0)
    }

    func testAmbiguousOrInvalidHistoryDoesNotProduceAnyLifetimeMetrics() {
        let row = log(-10)
        for duplicate in [row, log(-10, xp: 70)] {
            XCTAssertNil(summary([row, duplicate, log(0)]))
            XCTAssertNil(WordGameEngine.checkedCompletedRounds(logs: [row, duplicate]))
        }
        for invalid in [log(-2, reviewed: -1), log(-2, learned: -1),
                        log(-2, xp: -1), log(-2, rounds: -1),
                        log(-2, seconds: -1), log(-2, correct: -1), log(-2, reviewed: 1)] {
            XCTAssertNil(summary([invalid, log(0)]))
        }
        XCTAssertNil(summary([.init(dateKey: "", wordsReviewed: 0, wordsLearned: 0,
                                    xpEarned: 0, roundsCompleted: 0)]))
    }

    func testCounterOverflowNeverWrapsOrSaturates() {
        XCTAssertNil(summary([log(-1, xp: Int.max), log(0)]))
        XCTAssertNil(summary([log(-1, seconds: Int.max), log(0)]))
        XCTAssertNil(summary([log(-1, reviewed: Int.max), log(0)]))
        XCTAssertNil(summary([log(-1, rounds: Int.max), log(0)]))
        XCTAssertNil(WordGameEngine.checkedCompletedRounds(logs: [log(-1, rounds: Int.max), log(0)]))
        XCTAssertEqual(WordGameEngine.checkedCompletedRounds(logs: [log(-1, xp: Int.max), log(0)]), 2)
        XCTAssertNil(summary([], baseline: Int.max))
        XCTAssertNil(summary([], baseline: -1))
        XCTAssertNil(summary([], lexicon: .init(totalTajik: 1, tier90Count: -1,
            tier80Count: 0, tier70Count: 0, tierOtherCount: 0)))
    }

    func testUnknownRoundHistoryDoesNotClaimBeginnerOrPreventNormalRound() {
        XCTAssertFalse(WordGameEngine.isStarterWarmUp(completedRounds: nil))
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: nil, profileKind: .adult), 5)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: nil, profileKind: .child), 5)
    }
}
