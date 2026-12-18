import Foundation
import XCTest
@testable import TajikDictionary

final class OfflinePracticeBotOpeningTests: XCTestCase {
    private func bot(_ rows: [[Any]]) throws -> OfflinePracticeBotEngine {
        let data = try JSONSerialization.data(withJSONObject: ["words": ["en": rows]])
        return OfflinePracticeBotEngine(engine: try DuelWordEngine(data: data))
    }

    func testScopedOpeningTriesEligibleLetterOutsideOriginalStarterList() throws {
        let engine = try bot([
            [1, "apple", "a", "e", 500, "noun", "food"],
            [2, "zebra", "z", "a", 1, "noun", "animals"],
            [3, "ox", "o", "x", 900, "noun", "animals"],
        ])
        for difficulty in BotDifficulty.allCases {
            XCTAssertEqual(engine.pickOpeningWord(lang: "en", difficulty: difficulty, topicFilter: "Animals")?.id, 2)
        }
    }

    func testEmptyOrTooShortSelectedTopicNeverBorrowsUnscopedWord() throws {
        let engine = try bot([
            [1, "apple", "a", "e", 500, "noun", "food"],
            [2, "ox", "o", "x", 900, "noun", "animals"],
        ])
        XCTAssertNil(engine.pickOpeningWord(lang: "en", topicFilter: "plants"))
        XCTAssertNil(engine.pickOpeningWord(lang: "en", topicFilter: "animals"))
    }

    func testNeutralSpellingKeepsLegacyLanguageFallback() throws {
        let engine = try bot([[7, "ox", "o", "x", 1, "noun", "animals"]])
        for topic in ["", "  ", " ALL "] {
            XCTAssertEqual(engine.pickOpeningWord(lang: "en", topicFilter: topic)?.id, 7)
        }
    }

    func testExamTagUsesExistingFilterInsteadOfDisplayTopic() throws {
        let engine = try bot([
            [1, "apple", "a", "e", 500, "noun", "ielts", "toefl"],
            [2, "zebra", "z", "a", 1, "noun", "animals", "IELTS"],
        ])
        XCTAssertEqual(engine.pickOpeningWord(lang: "en", topicFilter: "ielts")?.id, 2)
    }
}
