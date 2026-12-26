import Foundation
import XCTest
@testable import TajikDictionary

final class DuelObservedEventHistoryTests: XCTestCase {
    private typealias Match = SupabaseSyncClient.RemoteDuelMatch
    private typealias Move = SupabaseSyncClient.RemoteDuelMove

    private func binding(uid: String = "uidA", matchID: String = "match", resume: Int64? = nil,
                         generation: String = "123e4567-e89b-42d3-a456-426614174000",
                         policy: String = "per_turn_45s") -> DuelMatchEventBinding {
        // Keep identifiers as synthetic values; no real account or native transport.
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "synthetic",
            createdAtMs: 1, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container))
        return DuelMatchEventBinding(id: UUID(), providerID: UUID(),
            request: DuelMatchEventRequest(launchID: UUID(), visitID: UUID(), foregroundGeneration: UUID(),
                owner: owner, installID: "different-install-id", matchID: matchID, language: "en",
                matchFormat: "classic", timerPolicy: policy, topicFilter: "", resumeAfterCursor: resume),
            participantUID: uid, serverGeneration: generation)
    }

    private func header(seq: Int = 0, status: String = "active", p2: String? = "uidB",
                        matchID: String = "match", letter: String = "a",
                        winner: String? = nil, reason: String? = nil, reaction: String? = nil,
                        turn: String? = nil, deadline: TimeInterval? = 100, lives: Int = 3,
                        bank: Int = 0, minLength: Int = 2, bank2: Int = 0, policy: String = "per_turn_45s") -> Match {
        Match(id: matchID, language: "en", mode: "ranked_classic", timerPolicy: policy,
            matchFormat: "classic", topicFilter: "", player1Id: "uidA", player2Id: p2, status: status,
            currentTurnPlayer: turn ?? (status == "active" ? (seq % 2 == 0 ? "uidA" : "uidB") : nil),
            requiredLetter: letter, turnSeq: seq,
            turnDeadlineEpoch: deadline, p1BankMs: bank, p2BankMs: bank2, p1Lives: lives, p2Lives: 3, minWordLength: minLength,
            winnerId: winner, endReason: reason, disputeReason: nil, p1Reaction: nil, p2Reaction: reaction)
    }

    private func move(seq: Int = 1, id: String? = nil, uid: String = "uidA", form: String = "en:w:10",
                      letter: String = "b") -> Move {
        Move(id: id ?? "match:\(seq)", turnSeq: seq, playerId: uid, submittedText: form, canonicalWord: form,
            lemmaEntryId: 10, nextLetter: letter, accepted: true)
    }

    private func event(_ b: DuelMatchEventBinding, _ cursor: Int64, _ header: Match,
                       _ move: Move? = nil, moveRevision: Int64? = nil,
                       generation: String? = nil) -> DuelMatchObservedEvent {
        .init(bindingID: b.id, cursor: cursor, serverGeneration: generation ?? b.serverGeneration,
            latestServerGeneration: move == nil ? nil : b.serverGeneration,
            latestServerRevision: move == nil ? nil : (moveRevision ?? cursor), header: header, latestMove: move)
    }

    func testContiguousObservedMovesAndSameTurnTerminal() {
        let b = binding()
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 40, header()), binding: b), .accepted)
        let one = event(b, 41, header(seq: 1, letter: "b"), move())
        XCTAssertEqual(state.consume(one, binding: b), .accepted)
        XCTAssertEqual(state.consume(one, binding: b), .duplicate)
        XCTAssertEqual(state.moves.count, 1)
        let terminal = event(b, 42, header(seq: 1, status: "finished", letter: "b", winner: "uidA", reason: "timeout"), move(), moveRevision: 41)
        XCTAssertEqual(state.consume(terminal, binding: b), .accepted)
        XCTAssertTrue(state.isTerminal)
        XCTAssertEqual(state.header?.winnerId, "uidA")
        XCTAssertEqual(state.moves.count, 1)
        XCTAssertEqual(state.consume(event(b, 43, header(seq: 1, letter: "b"), move()), binding: b), .rejected)
    }

    func testGapOrConflictingDuplicateHoldsWithoutCreatingHistory() {
        let b = binding()
        var gap = DuelObservedEventHistory()
        XCTAssertEqual(gap.consume(event(b, 5, header()), binding: b), .accepted)
        XCTAssertEqual(gap.consume(event(b, 7, header(seq: 2, letter: "b"), move(seq: 2, uid: "uidB")), binding: b), .rejected)
        XCTAssertTrue(gap.held)
        XCTAssertTrue(gap.moves.isEmpty)
        var duplicate = DuelObservedEventHistory()
        XCTAssertEqual(duplicate.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(duplicate.consume(event(b, 1, header(reaction: "nice_word")), binding: b), .rejected)
        XCTAssertTrue(duplicate.held)
        var missingPrefix = DuelObservedEventHistory()
        XCTAssertEqual(missingPrefix.consume(event(b, 8, header(seq: 2, letter: "b"), move(seq: 2)), binding: b), .rejected)
        XCTAssertTrue(missingPrefix.moves.isEmpty)
    }

    func testWrongParticipantRoomBindingAndTornLastAreRejected() {
        let b = binding()
        let other = binding(uid: "outsider")
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(other, 1, header()), binding: other), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(other, 1, header()), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header(matchID: "different")), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 2, header(seq: 1), move()), binding: b), .rejected) // letter disagrees
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 2, header(seq: 1, letter: "b"), move(uid: "outsider")), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 2, header(seq: 1, letter: "b"), move(form: "raw word")), binding: b), .rejected)
    }

    func testWaitingToActiveAndSameTurnChangedLastOrWinnerDenied() {
        let b = binding()
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header(status: "waiting", p2: nil)), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 2, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 3, header(seq: 1, letter: "b"), move()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 4, header(seq: 1, letter: "b"), move(id: "replacement"), moveRevision: 3), binding: b), .rejected)
        XCTAssertEqual(state.moves.count, 1)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header(status: "finished", winner: "outsider", reason: "timeout")), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header(status: "finished", winner: "uidA")), binding: b), .rejected)
    }

    func testBoundedDuplicateStreamAndNoLocallyInventedZeroCursor() {
        let b = binding()
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 0, header()), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 9_007_199_254_740_992, header()), binding: b), .rejected)
        state = DuelObservedEventHistory()
        let initial = event(b, 1, header())
        XCTAssertEqual(state.consume(initial, binding: b), .accepted)
        for _ in 1..<512 {
            XCTAssertEqual(state.consume(initial, binding: b), .duplicate)
        }
        XCTAssertEqual(state.consume(initial, binding: b), .rejected)
        XCTAssertTrue(state.held)
        XCTAssertTrue(state.moves.isEmpty)
    }

    func testServerGenerationAndLatestCommitRevisionMustCoherentlyMatchHeader() {
        let b = binding()
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 10, header(), generation: "123e4567-e89b-42d3-a456-426614174001"), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 10, header(seq: 1, letter: "b"), move(), moveRevision: 11), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 10, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 11, header(seq: 1, letter: "b"), move(), moveRevision: 10), binding: b), .rejected)
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 10, header(seq: 1, letter: "b"), move(), moveRevision: 9), binding: b), .rejected)
        XCTAssertTrue(state.moves.isEmpty) // complete first turn still lacks initial required-letter proof
        state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 8, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 9, header(seq: 1, letter: "b"), move(), moveRevision: 9), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 11, header(seq: 1, letter: "b", reaction: "nice_word"), move(), moveRevision: 10), binding: b), .rejected)
    }

    func testCanonicalServerUUIDAndFrozenLaunchOwner() {
        XCTAssertTrue(DuelEventWire.canonicalGeneration("123e4567-e89b-42d3-a456-426614174000"))
        for value in ["123e4567-e89b-12d3-a456-426614174000", "123e4567-e89b-42d3-7456-426614174000",
                      "123E4567-E89B-42D3-A456-426614174000", "123e4567-e89b-42d3-a456-426614174000\n"] {
            XCTAssertFalse(DuelEventWire.canonicalGeneration(value))
            let b = binding(generation: value)
            var state = DuelObservedEventHistory()
            XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .rejected)
        }
        let owner = binding().request.owner
        let other = binding().request.owner
        XCTAssertTrue(DuelEventWire.launchingOwnerCurrent(owner, actual: owner))
        XCTAssertFalse(DuelEventWire.launchingOwnerCurrent(nil, actual: owner))
        XCTAssertFalse(DuelEventWire.launchingOwnerCurrent(owner, actual: nil))
        XCTAssertFalse(DuelEventWire.launchingOwnerCurrent(owner, actual: other))
    }

    func testInitialLetterPriorActorAndOpaqueMoveIdentity() {
        let b = binding()
        var good = DuelObservedEventHistory()
        XCTAssertEqual(good.consume(event(b, 1, header(letter: "x")), binding: b), .accepted)
        XCTAssertEqual(good.initialRequiredLetter, "x")
        XCTAssertEqual(good.consume(event(b, 2, header(seq: 1, letter: "b"), move()), binding: b), .accepted)
        XCTAssertEqual(good.initialRequiredLetter, "x")
        var wrongActor = DuelObservedEventHistory()
        XCTAssertEqual(wrongActor.consume(event(b, 1, header(turn: "uidB")), binding: b), .accepted)
        XCTAssertEqual(wrongActor.consume(event(b, 2, header(seq: 1, letter: "b"), move()), binding: b), .rejected)
        var wrongNext = DuelObservedEventHistory()
        XCTAssertEqual(wrongNext.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(wrongNext.consume(event(b, 2, header(seq: 1, letter: "b", turn: "uidA"), move()), binding: b), .rejected)
        for malformed in [move(id: "unbound"), move(form: "en:w:11"), move(form: "en:i:10:01"), move(form: "en:i:10:"), move(form: "en:i:10:\u{0301}2")] {
            var state = DuelObservedEventHistory()
            XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .accepted)
            XCTAssertEqual(state.consume(event(b, 2, header(seq: 1, letter: "b"), malformed), binding: b), .rejected)
            XCTAssertTrue(state.moves.isEmpty)
        }
    }

    func testCoalescedReactionAndStrictTerminalRevisionAndCore() {
        let b = binding()
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 4, header(reaction: "thinking")), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 6, header(seq: 1, letter: "b"), move()), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 9, header(seq: 1, letter: "b", reaction: "nice_word"), move(), moveRevision: 6), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 10, header(seq: 1, status: "finished", letter: "b",
            winner: "uidA", reason: "timeout", deadline: nil), move(), moveRevision: 6), binding: b), .accepted)
        XCTAssertTrue(state.isTerminal)
        var initialTerminal = DuelObservedEventHistory()
        XCTAssertEqual(initialTerminal.consume(event(b, 1, header(status: "finished", winner: "uidA", reason: "timeout")), binding: b), .rejected)
        var sameRevisionTerminal = DuelObservedEventHistory()
        XCTAssertEqual(sameRevisionTerminal.consume(event(b, 1, header()), binding: b), .accepted)
        XCTAssertEqual(sameRevisionTerminal.consume(event(b, 2, header(seq: 1, letter: "b"), move()), binding: b), .accepted)
        XCTAssertEqual(sameRevisionTerminal.consume(event(b, 2, header(seq: 1, status: "finished", letter: "b", winner: "uidA", reason: "timeout"), move()), binding: b), .rejected)
        for changed in [
            header(letter: "b"),
            header(lives: 2),
            header(bank: 1),
            header(minLength: 3),
            header(deadline: 200),
            header(turn: "uidB"),
            header(status: "finished", winner: "uidA", reason: "timeout", lives: 2)
        ] {
            var core = DuelObservedEventHistory()
            XCTAssertEqual(core.consume(event(b, 1, header()), binding: b), .accepted)
            XCTAssertEqual(core.consume(event(b, 2, changed), binding: b), .rejected)
        }
    }

    func testChessClockWireRequiresBothExactIntegerBanksAndDisplaysInactiveUnchanged() throws {
        let base: [String: Any] = ["id":"room", "tp":"chess_45s", "st":"active",
            "p1":"uidA", "p2":"uidB", "turn":"uidA", "dl":145_000, "b1":45_000, "b2":32_000]
        let match = try XCTUnwrap(SupabaseSyncClient.parseMatchDict(base))
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 110).p1, 35_000)
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 110).p2, 32_000)
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 146).p1, 0)
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 0).p1, 45_000)
        for (field, value) in [("b1", true as Any), ("b2", 45_001 as Any), ("b1", 1.5 as Any),
                               ("b2", -1 as Any), ("dl", true as Any), ("dl", 0 as Any)] {
            var invalid = base
            invalid[field] = value
            XCTAssertNil(SupabaseSyncClient.parseMatchDict(invalid), field)
        }
        var missing = base
        missing.removeValue(forKey: "b2")
        XCTAssertNil(SupabaseSyncClient.parseMatchDict(missing))
        XCTAssertNotNil(SupabaseSyncClient.parseMatchDict(["id":"legacy", "tp":"per_turn_30s"]))
    }

    func testChessMoveCannotResetBankAndExactTerminalTimeoutIsAccepted() {
        let b = binding(policy: "chess_45s")
        let initial = header(deadline: 145, bank: 45_000, bank2: 45_000, policy: "chess_45s")
        let switched = header(seq: 1, letter: "b", deadline: 155, bank: 35_000, bank2: 45_000, policy: "chess_45s")
        var state = DuelObservedEventHistory()
        XCTAssertEqual(state.consume(event(b, 40, initial), binding: b), .accepted)
        XCTAssertEqual(state.consume(event(b, 41, switched, move()), binding: b), .accepted)
        let terminal = header(seq: 1, status: "finished", letter: "b", winner: "uidA", reason: "timeout",
                              turn: "uidB", deadline: 155, bank: 35_000, bank2: 0, policy: "chess_45s")
        XCTAssertEqual(state.consume(event(b, 42, terminal, move(), moveRevision: 41), binding: b), .accepted)
        XCTAssertTrue(state.isTerminal)
        for forged in [
            header(seq: 1, letter: "b", deadline: 155, bank: 45_000, bank2: 45_000, policy: "chess_45s"),
            header(seq: 1, letter: "b", deadline: 155, bank: 35_000, bank2: 44_000, policy: "chess_45s")
        ] {
            var invalid = DuelObservedEventHistory()
            XCTAssertEqual(invalid.consume(event(b, 40, initial), binding: b), .accepted)
            XCTAssertEqual(invalid.consume(event(b, 41, forged, move()), binding: b), .rejected)
        }
    }

    func testInitialChessTerminalRejectsImpossibleTimeoutWithoutPriorActiveEvent() {
        let b = binding(policy: "chess_45s")
        let valid = header(status: "finished", winner: "uidB", reason: "timeout", turn: "uidA",
                           deadline: 145, bank: 0, bank2: 45_000, policy: "chess_45s")
        var admitted = DuelObservedEventHistory()
        XCTAssertEqual(admitted.consume(event(b, 3, valid), binding: b), .accepted)
        for invalid in [
            header(status: "finished", winner: "uidA", reason: "timeout", turn: "uidA", deadline: 145, bank: 0, bank2: 45_000, policy: "chess_45s"),
            header(status: "finished", winner: "uidB", reason: "timeout", turn: "uidA", deadline: 145, bank: 0, bank2: 0, policy: "chess_45s"),
            header(status: "finished", winner: "uidB", reason: "timeout", turn: "uidA", deadline: 145, bank: 1, bank2: 45_000, policy: "chess_45s"),
            header(status: "finished", winner: "uidB", reason: "resign", turn: "uidA", deadline: 145, bank: 0, bank2: 45_000, policy: "chess_45s"),
            header(status: "voided", reason: "void", turn: "uidA", deadline: 145, bank: 0, bank2: 45_000, policy: "chess_45s")
        ] {
            var denied = DuelObservedEventHistory()
            XCTAssertFalse(invalid.hasValidChessBanks)
            XCTAssertEqual(denied.consume(event(b, 3, invalid), binding: b), .rejected)
        }
        let raw: [String: Any] = ["id":"room", "tp":"chess_45s", "st":"finished", "p1":"uidA", "p2":"uidB",
            "turn":"uidA", "dl":145_000, "b1":0, "b2":45_000, "endReason":"timeout", "winner":"uidB"]
        XCTAssertNotNil(SupabaseSyncClient.parseMatchDict(raw))
        var bothZero = raw
        bothZero["b2"] = 0
        XCTAssertNil(SupabaseSyncClient.parseMatchDict(bothZero))
    }

    func testThirtySecondWireAndHistoryArePolicySizedNotLegacyFortyFive() throws {
        let base: [String: Any] = ["id":"room", "tp":"chess_30s", "st":"active",
            "p1":"uidA", "p2":"uidB", "turn":"uidA", "dl":130_000, "b1":30_000, "b2":20_000]
        let match = try XCTUnwrap(SupabaseSyncClient.parseMatchDict(base))
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 110).p1, 20_000)
        XCTAssertEqual(match.chessRemainingMs(nowEpoch: 110).p2, 20_000)
        var wrongCap = base
        wrongCap["b1"] = 30_001
        XCTAssertNil(SupabaseSyncClient.parseMatchDict(wrongCap))
        wrongCap["tp"] = "chess_45s"
        XCTAssertNotNil(SupabaseSyncClient.parseMatchDict(wrongCap))
        let b = binding(policy: "chess_30s")
        var state = DuelObservedEventHistory()
        let initial = header(deadline: 130, bank: 30_000, bank2: 30_000, policy: "chess_30s")
        XCTAssertEqual(state.consume(event(b, 40, initial), binding: b), .accepted)
        let switched = header(seq: 1, letter: "b", deadline: 140, bank: 20_000, bank2: 30_000, policy: "chess_30s")
        XCTAssertEqual(state.consume(event(b, 41, switched, move()), binding: b), .accepted)
        let timeout = header(seq: 1, status: "finished", letter: "b", winner: "uidA", reason: "timeout",
            turn: "uidB", deadline: 140, bank: 20_000, bank2: 0, policy: "chess_30s")
        XCTAssertEqual(state.consume(event(b, 42, timeout, move(), moveRevision: 41), binding: b), .accepted)
        var forged = DuelObservedEventHistory()
        let inflated = header(deadline: 145, bank: 45_000, bank2: 45_000, policy: "chess_30s")
        XCTAssertEqual(forged.consume(event(b, 40, inflated), binding: b), .rejected)
    }

}
