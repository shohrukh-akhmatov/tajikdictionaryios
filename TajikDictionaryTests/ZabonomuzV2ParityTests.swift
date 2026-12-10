import XCTest
@testable import TajikDictionary

final class ZabonomuzV2ParityTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testFsrsMatchesSharedGoldenVectorsAndSkillGating() throws {
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/fsrs_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let initCases = try XCTUnwrap(root["initialCases"] as? [[String: Any]])
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for item in initCases {
            let grade = try XCTUnwrap(item["rating"] as? Int)
            let rating = try XCTUnwrap(FsrsRating(rawValue: grade))
            let exp = try XCTUnwrap(item["expected"] as? [String: Any])
            let res = FsrsScheduler.review(current: FsrsState(), rating: rating, elapsedDays: 0, now: now)
            XCTAssertEqual(res.state.stabilityDays, (exp["stability"] as? NSNumber)?.doubleValue ?? 0, accuracy: 1e-4)
            XCTAssertEqual(res.state.difficulty, (exp["difficulty"] as? NSNumber)?.doubleValue ?? 0, accuracy: 1e-4)
            XCTAssertEqual(res.state.reps, exp["reps"] as? Int)
            XCTAssertEqual(res.state.lapses, exp["lapses"] as? Int)
            XCTAssertEqual(res.intervalDays, exp["intervalDays"] as? Int)
        }

        // Recognition alone does not graduate a card to KNOWN
        let highStab = FsrsState(stabilityDays: 25.0, difficulty: 2.0, reps: 2, lapses: 0, vocabState: .review)
        let recogOnly = FsrsScheduler.review(current: highStab, rating: .good, elapsedDays: 20, now: now, skill: .recognition)
        XCTAssertNotEqual(recogOnly.state.vocabState, .known)

        let produced = FsrsScheduler.review(current: recogOnly.state, rating: .good, elapsedDays: 20, now: now, skill: .production)
        XCTAssertEqual(produced.state.vocabState, .known)
    }

    func testUzbekTransliterator() {
        XCTAssertEqual(UzbekTransliterator.toCyrillic("o'zbekiston"), "ўзбекистон")
        XCTAssertEqual(UzbekTransliterator.toCyrillic("erkin"), "эркин")
        XCTAssertEqual(UzbekTransliterator.toCyrillic("gʻalla"), "ғалла")
        XCTAssertEqual(UzbekTransliterator.toLatin("ўзбек"), "o\u{02BB}zbek")
        XCTAssertEqual(UzbekTransliterator.toLatin("ғалаба"), "g\u{02BB}alaba")
        XCTAssertTrue(UzbekTransliterator.looksLatin("Oʻzbekiston"))
        XCTAssertTrue(UzbekTransliterator.looksCyrillic("ўзбек"))
    }

    func testZeroWillpowerEngineAndAdPacing() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cal = Calendar(identifier: .gregorian)
        let d1 = cal.date(byAdding: .day, value: -4, to: now)!
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.dateFormat = "yyyy-MM-dd"

        let cards = [
            WordProgressSnapshot(entryId: 1, masteryStage: 2, stabilityDays: 10, repetitions: 2, lastReviewedAt: d1, nextReviewAt: now.addingTimeInterval(-60))
        ]
        let logs = [DailyStudySnapshot(dateKey: fmt.string(from: d1), wordsReviewed: 5, wordsLearned: 1, xpEarned: 20, roundsCompleted: 1)]
        let plan = ZeroWillpowerEngine.buildComebackPlan(cards: cards, logs: logs, now: now)
        XCTAssertNotNil(plan)
        XCTAssertEqual(plan?.daysAway, 4)

        let rounds = AdConfig.roundsBetweenInterstitials
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, daysSinceInstall: 2, lifetimeRounds: 10))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, daysSinceInstall: 5, lifetimeRounds: 4))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, interstitialsShownToday: AdConfig.maxInterstitialsPerDay))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, adsSuppressed: true))
        XCTAssertTrue(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000))
    }
}
