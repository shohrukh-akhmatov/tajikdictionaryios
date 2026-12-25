import XCTest
@testable import TajikDictionary

final class WordGameRoundShareAccuracyTests: XCTestCase {
    func testNoAttemptRoundOmitsOnlyUnmeasuredAccuracyFromCardAndShareText() {
        let accuracy = WordGameRoundAccuracy.percent(firstTryCorrectCount: 0, totalAttempts: 0)
        XCTAssertNil(accuracy)
        let card = ShareCardContent.round(xp: 15, accuracy: accuracy, newWords: 3, streakDays: 2, cefr: "B2")
        XCTAssertEqual(card.stats, [
            .init(value: "+15", label: "XP"),
            .init(value: "3", label: AppLanguage.localized("New words")),
            .init(value: "2", label: AppLanguage.localized("Streak"))
        ])
        XCTAssertFalse(card.shareText.contains(AppLanguage.localized("Accuracy")))
        XCTAssertFalse(card.shareText.contains("0%"))
        XCTAssertTrue(card.shareText.contains("+15"))
        XCTAssertNil(card.subtitle)
    }

    func testAttemptedRoundRetainsMeasuredZeroAndExistingRounding() {
        let accuracy = WordGameRoundAccuracy.percent(firstTryCorrectCount: 0, totalAttempts: 3)
        XCTAssertEqual(accuracy, 0)
        let card = ShareCardContent.round(xp: 0, accuracy: accuracy, newWords: 0, streakDays: 0, cefr: "A0")
        XCTAssertEqual(card.stats, [
            .init(value: "+0", label: "XP"),
            .init(value: "0%", label: AppLanguage.localized("Accuracy"))
        ])
        XCTAssertTrue(card.shareText.contains("\(AppLanguage.localized("Accuracy")): 0%"))
        XCTAssertEqual(WordGameRoundAccuracy.percent(firstTryCorrectCount: 2, totalAttempts: 3), 67)
        XCTAssertEqual(WordGameRoundAccuracy.percent(firstTryCorrectCount: 3, totalAttempts: 3), 100)
    }
}
