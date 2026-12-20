import Foundation
import XCTest
@testable import TajikDictionary

final class WordGameDueQueueTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func card(_ id: Int64, _ sentence: String, preview: String = "word") -> WordCardCandidate {
        WordCardCandidate(
            entryId: id,
            language: .tajik,
            headword: "word\(id)",
            preview: preview,
            pos: nil,
            frequency: 90,
            topic: nil,
            exampleTg: nil,
            examplePartner: nil,
            curriculumRank: Int(id),
            clozeEn: sentence
        )
    }

    private func progress(
        _ id: Int64,
        dueIn seconds: TimeInterval,
        skipped: Bool = false,
        reviewed: Bool = true
    ) -> WordProgressSnapshot {
        WordProgressSnapshot(
            entryId: id,
            stabilityDays: 3,
            lastReviewedAt: reviewed ? now.addingTimeInterval(-86_400) : nil,
            nextReviewAt: now.addingTimeInterval(seconds),
            isKnownSkipped: skipped
        )
    }

    private func ids(
        _ cards: [WordCardCandidate],
        _ rows: [WordProgressSnapshot],
        limit: Int
    ) -> [Int64] {
        WordGameEngine.buildDueRoundQueue(
            candidates: cards,
            progressById: Dictionary(uniqueKeysWithValues: rows.map { ($0.entryId, $0) }),
            now: now,
            roundSize: limit
        ).map(\.entryId)
    }

    func testDuplicateSentenceCannotDisplaceDueAtNowWithFutureReview() {
        let cards = [
            card(4, "The {{next}} day."),
            card(2, "We saw a {{train}}."),
            card(3, "Try {{today}}."),
            card(1, "We {{saw}} a train.")
        ]
        XCTAssertEqual(
            ids(cards, [progress(1, dueIn: -1), progress(2, dueIn: 0),
                        progress(3, dueIn: 1), progress(4, dueIn: 2)], limit: 3),
            [1, 2, 3]
        )
    }

    func testAllDueStillPrefersDifferentSentencesWithinCapacity() {
        let cards = [
            card(1, "We {{saw}} a train."),
            card(2, "We saw a {{train}}."),
            card(3, "Try {{today}}.")
        ]
        let rows = cards.map { progress($0.entryId, dueIn: -1) }
        XCTAssertEqual(ids(cards, rows, limit: 2), [1, 3])
        XCTAssertEqual(ids(cards, rows, limit: 3), [1, 3, 2])
    }

    func testFillersPreferFreshSentenceButCanUseDuplicateWhenSpaceRemains() {
        let cards = [
            card(1, "We {{saw}} a train."),
            card(2, "We saw a {{train}}."),
            card(3, "Try {{today}}.")
        ]
        let rows = [progress(1, dueIn: 0), progress(2, dueIn: 1), progress(3, dueIn: 2)]
        XCTAssertEqual(ids(cards, rows, limit: 2), [1, 3])
        XCTAssertEqual(ids(cards, rows, limit: 3), [1, 3, 2])
    }

    func testDuplicateDueAndFutureIDsDoNotConsumeCapacity() {
        let due = card(1, "Try {{today}}.")
        let soon = card(2, "We saw a {{train}}.")
        let later = card(3, "The {{next}} day.")
        XCTAssertEqual(
            ids([due, due, due, soon, soon, later],
                [progress(1, dueIn: 0), progress(2, dueIn: 1), progress(3, dueIn: 2)], limit: 3),
            [1, 2, 3]
        )
    }

    func testNoDueUsesPriorSoonestEligibleOrderAndDiversity() {
        let cards = [
            card(4, "Skip {{this}}."),
            card(5, "Never {{reviewed}}."),
            card(6, "No {{history}}."),
            card(7, "Blank {{preview}}.", preview: " "),
            card(3, "Try {{today}}."),
            card(2, "We saw a {{train}}."),
            card(1, "We {{saw}} a train.")
        ]
        let rows = [progress(1, dueIn: 1), progress(2, dueIn: 2), progress(3, dueIn: 3),
                    progress(4, dueIn: -3, skipped: true),
                    progress(5, dueIn: -2, reviewed: false), progress(7, dueIn: 0)]
        XCTAssertEqual(ids(cards, rows, limit: 2), [1, 3])
        XCTAssertEqual(ids(cards, rows, limit: 8), [1, 3, 2])
        XCTAssertTrue(ids(cards, rows, limit: 0).isEmpty)
    }
}
