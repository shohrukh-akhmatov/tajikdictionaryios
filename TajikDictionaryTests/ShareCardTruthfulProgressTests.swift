import XCTest
@testable import TajikDictionary

final class ShareCardTruthfulProgressTests: XCTestCase {
    private func summary(streakDays: Int) -> GamificationSummary {
        .init(totalXp: 375, level: 4, levelTitle: "Speaker",
              xpInCurrentLevel: 75, xpForNextLevel: 100,
              currentStreakDays: streakDays, longestStreakDays: 9,
              activeDaysCount: 12, totalStudySeconds: 600, totalReviews: 20,
              overallAccuracyPercent: 75, todayReviewed: 5, todayLearned: 3,
              dailyGoal: 10, encounteredCount: 19, learningCount: 4,
              masteredCount: 8, dueNowCount: 1, estimatedKnownWords: 3200,
              textRecognitionPercent: 88, cefrLevel: .b2, totalLexiconCount: 5000,
              tierBreakdown: [], recent7Days: [], badges: [])
    }

    func testProgressSharesRecordedMetricsNotVocabularyProficiency() {
        let card = ShareCardContent.progress(summary(streakDays: 3))
        XCTAssertEqual(card.headline, AppLanguage.localized("\(3)-day streak!"))
        XCTAssertNil(card.subtitle)
        XCTAssertEqual(card.stats, [
            .init(value: "375", label: "XP"),
            .init(value: "8", label: AppLanguage.localized("Mastered")),
            .init(value: "12", label: AppLanguage.localized("Active days")),
            .init(value: "3", label: AppLanguage.localized("Streak"))
        ])
        XCTAssertFalse(card.shareText.contains("3200"))
        XCTAssertFalse(card.shareText.contains("B2"))
    }

    func testInactiveStreakUsesNeutralProgressHeadline() {
        let card = ShareCardContent.progress(summary(streakDays: 0))
        XCTAssertEqual(card.headline, AppLanguage.localized("Progress"))
        XCTAssertEqual(card.stats.last, .init(value: "0", label: AppLanguage.localized("Streak")))
    }

    func testRoundRetainsMeasuredPracticeButNotInferredLanguageLevel() {
        let card = ShareCardContent.round(xp: 20, accuracy: 75, newWords: 3, streakDays: 2, cefr: "B2")
        XCTAssertEqual(card.headline, AppLanguage.localized("Round complete!"))
        XCTAssertNil(card.subtitle)
        XCTAssertEqual(card.stats, [
            .init(value: "+20", label: "XP"),
            .init(value: "75%", label: AppLanguage.localized("Accuracy")),
            .init(value: "3", label: AppLanguage.localized("New words")),
            .init(value: "2", label: AppLanguage.localized("Streak"))
        ])
        XCTAssertFalse(card.shareText.contains("B2"))
        let zero = ShareCardContent.round(xp: 0, accuracy: 0, newWords: 0, streakDays: 0, cefr: "A0")
        XCTAssertEqual(zero.stats.count, 2)
        XCTAssertNil(zero.subtitle)
    }

    func testChessDuelCardUsesTotalBankRatherThanPerTurnCopy() {
        let chess = ShareCardContent.duelResult(won: true, endReason: "timeout",
            opponentLabel: "Rival", language: "en", turnSeconds: 45,
            totalWords: 5, longestWord: "example", myWordsCount: 3, usesChessBank: true)
        XCTAssertEqual(chess.stats.last, .init(value: "45s", label: AppLanguage.localized("Time per player")))
        XCTAssertEqual(chess.subtitle, String(format: AppLanguage.localized("vs %@ · %ds/player · %@"), "Rival", 45, "EN"))
        XCTAssertEqual(chess.badge, String(format: AppLanguage.localized("WORD-CHAIN DUEL · %dS EACH"), 45))
        let legacy = ShareCardContent.duelResult(won: true, endReason: "timeout",
            opponentLabel: "Rival", language: "en", turnSeconds: 45,
            totalWords: 5, longestWord: "example", myWordsCount: 3)
        XCTAssertEqual(legacy.stats.last, .init(value: "45s", label: AppLanguage.localized("Turn time")))
        XCTAssertEqual(legacy.subtitle, String(format: AppLanguage.localized("vs %@ · %ds/turn · %@"), "Rival", 45, "EN"))
    }
}
