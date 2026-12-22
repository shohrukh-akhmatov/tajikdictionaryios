import XCTest
@testable import TajikDictionary

final class DynamicDueCapTests: XCTestCase {
    func testEffectiveCapsRespectDailyGoalAndComeback() {
        let expectations = [(Int.min, 25), (5, 25), (10, 25), (15, 25), (25, 25),
                            (20, 25), (35, 35), (40, 40), (50, 50), (Int.max, 50)]
        for (goal, expected) in expectations {
            XCTAssertEqual(ZeroWillpowerEngine.effectiveDueCap(dailyGoal: goal, isComebackMode: false), expected)
            XCTAssertEqual(ZeroWillpowerEngine.effectiveDueCap(dailyGoal: goal, isComebackMode: true), 7)
        }
    }

    func testSuggestedDueQueuePreservesEligibleOrderingAtEachCap() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let last = now.addingTimeInterval(-30 * 86_400)
        let eligible = (1...60).map { id in
            WordProgressSnapshot(entryId: Int64(id), stabilityDays: Double(id), repetitions: 1,
                                 lastReviewedAt: last, nextReviewAt: now)
        }
        let future = WordProgressSnapshot(entryId: 61, stabilityDays: 1, repetitions: 1,
                                          lastReviewedAt: last, nextReviewAt: now.addingTimeInterval(1))
        let known = WordProgressSnapshot(entryId: 62, stabilityDays: 1, repetitions: 1,
                                         lastReviewedAt: last, nextReviewAt: now, isKnownSkipped: true)
        let cards = Array(eligible.reversed()) + [future, known]

        let baseline = ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, now: now, cap: 60)
        XCTAssertEqual(baseline.count, 60)
        XCTAssertFalse(baseline.contains { $0.entryId == 61 || $0.entryId == 62 })
        for (goal, isComeback, expected) in [(5, false, 25), (35, false, 35),
                                              (50, false, 50), (50, true, 7)] {
            let cap = ZeroWillpowerEngine.effectiveDueCap(dailyGoal: goal, isComebackMode: isComeback)
            let selected = ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, now: now, cap: cap)
            XCTAssertEqual(selected.map(\.entryId), baseline.prefix(expected).map(\.entryId))
        }
        let small = ZeroWillpowerEngine.capVisibleDueQueue(cards: Array(eligible.prefix(3)),
                                                          now: now, cap: 50)
        XCTAssertEqual(small.count, 3)
    }

    func testMountedSuggestionUsesStudyLogComebackEligibility() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cards = (1...55).map {
            WordProgressSnapshot(entryId: Int64($0), stabilityDays: 1, repetitions: 1,
                                 lastReviewedAt: now.addingTimeInterval(-86_400), nextReviewAt: now)
        }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        func log(daysAgo: Int, reviewed: Int) throws -> DailyStudySnapshot {
            let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -daysAgo, to: now))
            return DailyStudySnapshot(dateKey: formatter.string(from: day), wordsReviewed: reviewed,
                                      wordsLearned: 0, xpEarned: 0, roundsCompleted: 0)
        }
        let recent = try log(daysAgo: 1, reviewed: 1)
        let away = try log(daysAgo: 4, reviewed: 1)
        let noReview = try log(daysAgo: 4, reviewed: 0)
        XCTAssertEqual(ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, logs: [], dailyGoal: 50, now: now).count, 50)
        XCTAssertEqual(ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, logs: [noReview], dailyGoal: 50, now: now).count, 50)
        XCTAssertEqual(ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, logs: [away, recent], dailyGoal: 40, now: now).count, 40)
        XCTAssertEqual(ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, logs: [away], dailyGoal: 50, now: now).count, 7)
    }
}
