import XCTest
@testable import TajikDictionary

final class DuelObservedHistoryTests: XCTestCase {
    private func scope(_ match: String = "fixture", actor: String = "p1", format: String = "classic", p2: String? = "p2") -> DuelObservedHistoryScope {
        DuelObservedHistoryScope(matchId: match, actorId: actor, player1Id: "p1", player2Id: p2,
                                 language: "en", matchFormat: format, timerPolicy: "per_turn_30s", topicFilter: "")
    }

    private func row(_ seq: Int, id: String? = nil, player: String? = nil, submitted: String? = nil,
                     canonical: String = "fixture", lemma: Int64? = nil, next: String = "e", accepted: Bool = true)
        -> SupabaseSyncClient.RemoteDuelMove {
        .init(id: id ?? "move-\(seq)", turnSeq: seq, playerId: player ?? (seq % 2 == 1 ? "p1" : "p2"),
              submittedText: submitted ?? "en:w:\(seq)", canonicalWord: canonical,
              lemmaEntryId: lemma ?? Int64(seq), nextLetter: next, accepted: accepted)
    }

    func testExactRepeatedHistoryAndSameSequenceChange() {
        var evidence = DuelObservedHistory()
        let first = row(1)
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        for changed in [
            row(1, id: "replacement"), row(1, player: "p2"), row(1, submitted: "en:w:99"),
            row(1, canonical: "changed"), row(1, lemma: 99), row(1, next: "a"), row(1, accepted: false)
        ] {
            XCTAssertFalse(evidence.admits(scope(), turnSeq: 1, moves: [changed]))
        }
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
    }

    func testPartialOutOfOrderAndRegressedHistory() {
        var evidence = DuelObservedHistory()
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 2, moves: [row(2)]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 2, moves: [row(2), row(1)]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 2, moves: [row(1), row(1)]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 2, moves: [row(1), row(2)]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 1, moves: [row(1)]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 3, moves: [row(1), row(2), row(3, player: "foreign")]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 3, moves: [row(1), row(2), row(3)]))
    }

    func testRepeatedRowIDAcrossDistinctTurnsCannotPolluteRetainedHistory() {
        var evidence = DuelObservedHistory()
        let first = row(1)
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 2, moves: [first, row(2, id: first.id)]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 2, moves: [first, row(2, id: " ")]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 2, moves: [first, row(2)]))
    }

    func testCanonicalDisplayEquivalenceDoesNotChangeWireIdentity() {
        var evidence = DuelObservedHistory()
        let composed = "synthetic-\u{00e9}"
        let decomposed = "synthetic-e\u{0301}"
        XCTAssertEqual(composed, decomposed)
        XCTAssertNotEqual(Array(composed.utf8), Array(decomposed.utf8))
        let first = row(1, id: composed, submitted: composed, canonical: composed, next: composed)
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        for changed in [
            row(1, id: decomposed, submitted: composed, canonical: composed, next: composed),
            row(1, id: composed, submitted: decomposed, canonical: composed, next: composed),
            row(1, id: composed, submitted: composed, canonical: decomposed, next: composed),
            row(1, id: composed, submitted: composed, canonical: composed, next: decomposed)
        ] {
            XCTAssertFalse(evidence.admits(scope(), turnSeq: 1, moves: [changed]))
        }
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [first]))
        // Participant and scope identities use the same raw-byte comparison.
        let originalActor = DuelObservedHistoryScope(matchId: "scope", actorId: composed, player1Id: composed,
            player2Id: "partner", language: "en", matchFormat: "classic", timerPolicy: "per_turn_30s", topicFilter: "")
        let changedActor = DuelObservedHistoryScope(matchId: "scope", actorId: decomposed, player1Id: composed,
            player2Id: "partner", language: "en", matchFormat: "classic", timerPolicy: "per_turn_30s", topicFilter: "")
        var scopeEvidence = DuelObservedHistory()
        XCTAssertNotEqual(originalActor, changedActor)
        XCTAssertTrue(scopeEvidence.admits(originalActor, turnSeq: 1, moves: [row(1, player: composed)]))
        XCTAssertFalse(scopeEvidence.admits(changedActor, turnSeq: 1, moves: [row(1, player: composed)]))
        XCTAssertFalse(scopeEvidence.admits(originalActor, turnSeq: 1, moves: [row(1, player: decomposed)]))
    }

    func testSameMatchAuthorityChangeOrNewMatch() {
        var evidence = DuelObservedHistory()
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [row(1)]))
        XCTAssertFalse(evidence.admits(scope(actor: "p2"), turnSeq: 1, moves: [row(1)]))
        XCTAssertFalse(evidence.admits(scope(format: "escalating"), turnSeq: 1, moves: [row(1)]))
        XCTAssertFalse(evidence.admits(scope(p2: nil), turnSeq: 1, moves: [row(1)]))
        XCTAssertFalse(evidence.admits(scope("next"), turnSeq: 2, moves: [row(2)]))
        XCTAssertTrue(evidence.admits(scope(), turnSeq: 1, moves: [row(1)]))
        XCTAssertTrue(evidence.admits(scope("next"), turnSeq: 1, moves: [row(1, id: "other-match")]))
        XCTAssertFalse(evidence.admits(scope(), turnSeq: 1, moves: [row(1)]))
    }
}
