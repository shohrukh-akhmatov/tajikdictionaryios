import Foundation
import XCTest
@testable import TajikDictionary

final class WritingDuePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func row(_ id: Int64, _ word: String, lang: String = Language.english.rawValue,
                     state: String = VocabState.review.rawValue, stability: Double = 3,
                     reviewed: Date? = Date(timeIntervalSince1970: 100),
                     due: Date = Date(timeIntervalSince1970: 900), repetitions: Int = 1,
                     known: Bool = false, suspended: Bool = false) -> WritingDueCandidate {
        .init(entryID: id, lang: lang, headword: word, state: state, stabilityDays: stability,
              reviewedAt: reviewed, dueAt: due, repetitions: repetitions, known: known, suspended: suspended)
    }

    func testExactEnglishDueReviewOnlyAndNoInventedTargets() {
        let valid = [row(1, "book"), row(2, "train"), row(3, "market"), row(4, "friend")]
        let rejected = [
            row(5, "foreign", lang: Language.russian.rawValue),
            row(6, "new", state: VocabState.new.rawValue),
            row(7, "known", state: VocabState.known.rawValue),
            row(8, "skipped", known: true), row(9, "suspended", suspended: true),
            row(10, "weak", stability: 2.99), row(11, "invalid", stability: .nan),
            row(12, "future", due: Date(timeIntervalSince1970: 1_001)),
            row(13, "unreviewed", reviewed: nil), row(14, "noReps", repetitions: 0),
            row(15, "reviewFuture", reviewed: Date(timeIntervalSince1970: 1_100)),
            row(16, "reversed", reviewed: Date(timeIntervalSince1970: 950)),
            row(17, "two words"), row(18, "123")
        ]
        XCTAssertEqual(WritingDuePolicy.select(valid + rejected, mode: .tjEn, now: now).map(\.entryID), [1, 2, 3])
        XCTAssertTrue(WritingDuePolicy.select(valid, mode: .tjRu, now: now).isEmpty)
        XCTAssertTrue(WritingDuePolicy.select([valid[0]], mode: .tjEn, now: now).isEmpty)
        // A non-due duplicate English headword is still ambiguous; neither
        // numeric ID nor a guessed sense is chosen to fill the target count.
        let duplicate = row(99, "BOOK", due: Date(timeIntervalSince1970: 1_001))
        XCTAssertEqual(WritingDuePolicy.select(valid + [duplicate], mode: .tjEn, now: now).map(\.entryID), [2, 3, 4])
        XCTAssertTrue(WritingDuePolicy.select(valid + [row(1, "other")], mode: .tjEn, now: now).isEmpty)
        XCTAssertEqual(WritingDuePolicy.select(valid + [row(98, " BOOK ")], mode: .tjEn, now: now).map(\.entryID), [2, 3, 4])
        XCTAssertTrue(WritingDuePolicy.select([row(1, "Book"), row(2, "book"), row(3, "train")],
            mode: .tjEn, now: now).isEmpty)
    }

    func testPresenceIsWholeTokenNotSubstringOrSemanticCredit() {
        XCTAssertTrue(WritingDuePolicy.contains("market", in: "I visited the MARKET, yesterday."))
        XCTAssertFalse(WritingDuePolicy.contains("market", in: "A marketplace is open."))
        XCTAssertFalse(WritingDuePolicy.contains("art", in: "party"))
        XCTAssertFalse(WritingDuePolicy.contains("friend", in: "friendly"))
        XCTAssertFalse(WritingDuePolicy.contains("book", in: "books")) // no guessed inflection
        XCTAssertFalse(WritingDuePolicy.contains("market", in: "super-market"))
        XCTAssertTrue(WritingDuePolicy.contains("don't", in: "I DON’T know."))
        XCTAssertTrue(WritingDuePolicy.contains("tea room", in: "the tea room is open"))
        XCTAssertFalse(WritingDuePolicy.contains("tea room", in: "tea in that room"))
        XCTAssertFalse(WritingDuePolicy.contains("", in: "anything"))
    }

    func testStoredWordPresenceUsesRawASCIITokenBoundaryWithoutLookalikes() {
        XCTAssertTrue(WritingDuePolicy.containsStored("market", in: "At the MARKET, today."))
        XCTAssertTrue(WritingDuePolicy.containsStored("market", in: "“market”"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "marketplace"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "super-market"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market_id"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market's"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market’s"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "marKet"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "ｍarket"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "mаrket"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "markets"))
        XCTAssertFalse(WritingDuePolicy.containsStored("a", in: "a"))
        // A standalone mark, spacing/enclosing mark, or adjacent number
        // remains part of the token, matching Android's Unicode scalar rule.
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "\u{0301}market"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market\u{0301}"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "\u{0903}market"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market\u{20DD}"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market\u{2160}"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "\u{00B2}market"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "'market'"))
        XCTAssertFalse(WritingDuePolicy.containsStored("market", in: "market2"))
        XCTAssertTrue(WritingDuePolicy.containsStored("market", in: "—market!"))
        XCTAssertTrue(WritingDuePolicy.containsStored("market", in: "\u{0301} market."))
        XCTAssertTrue(WritingDuePolicy.containsStored("market", in: "(MARKET)"))
    }

    func testMonotonicTimerRetiresOldGenerationAndPausesWithoutForcingSubmit() {
        var timer = WritingStudioTimer()
        let initial = timer.generation
        XCTAssertEqual(timer.displaySeconds, 60)
        XCTAssertTrue(timer.start(at: 100))
        XCTAssertNotEqual(timer.generation, initial)
        let active = timer.generation
        XCTAssertFalse(timer.start(at: 101))
        XCTAssertTrue(timer.update(at: 112))
        XCTAssertEqual(timer.displaySeconds, 48)
        let beforeRegression = timer
        XCTAssertFalse(timer.update(at: 111))
        XCTAssertEqual(timer, beforeRegression)
        XCTAssertTrue(timer.pause(at: 112))
        XCTAssertFalse(timer.running)
        XCTAssertNotEqual(timer.generation, active)
        XCTAssertTrue(timer.update(at: 500))
        XCTAssertEqual(timer.displaySeconds, 48)
        XCTAssertTrue(timer.start(at: 1_000))
        let resumed = timer.generation
        XCTAssertTrue(timer.update(at: 1_048))
        XCTAssertEqual(timer.displaySeconds, 0)
        XCTAssertFalse(timer.running)
        XCTAssertNotEqual(timer.generation, resumed)
        XCTAssertFalse(timer.start(at: .infinity))
        XCTAssertTrue(timer.start(at: 1_049))
        XCTAssertEqual(timer.displaySeconds, 60)
    }
}
