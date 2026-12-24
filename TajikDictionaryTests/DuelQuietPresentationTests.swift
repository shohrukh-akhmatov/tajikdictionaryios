import Foundation
import XCTest
@testable import TajikDictionary

final class DuelQuietPresentationTests: XCTestCase {
    private func owner() -> WordGameMountedOwner {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        return .init(settingsID: ObjectIdentifier(settings), profileID: "synthetic",
                     createdAtMs: 1, kind: .adult, activation: UUID(),
                     contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
    }

    private func binding() -> DuelMatchEventBinding {
        .init(id: UUID(), providerID: UUID(),
            request: .init(launchID: UUID(), visitID: UUID(), foregroundGeneration: UUID(),
                owner: owner(), installID: "synthetic-install", matchID: "synthetic-match",
                language: "en", matchFormat: "classic", timerPolicy: "per_turn_45s",
                topicFilter: "", resumeAfterCursor: nil),
            participantUID: "synthetic-player",
            serverGeneration: "123e4567-e89b-42d3-a456-426614174000")
    }

    private func rebound(_ original: DuelMatchEventBinding, owner: WordGameMountedOwner? = nil,
                         visit: UUID? = nil, match: String? = nil, generation: String? = nil,
                         participant: String? = nil) -> DuelMatchEventBinding {
        let r = original.request
        return .init(id: UUID(), providerID: original.providerID,
            request: .init(launchID: r.launchID, visitID: visit ?? r.visitID, foregroundGeneration: UUID(),
                owner: owner ?? r.owner, installID: r.installID, matchID: match ?? r.matchID,
                language: r.language, matchFormat: r.matchFormat, timerPolicy: r.timerPolicy,
                topicFilter: r.topicFilter, resumeAfterCursor: 3),
            participantUID: participant ?? original.participantUID,
            serverGeneration: generation ?? original.serverGeneration)
    }

    func testQuietHidesImmediatelyAndDoesNotReplayHiddenHeader() throws {
        let b = binding()
        var state = DuelQuietPresentation()
        XCTAssertNil(state.receipt(for: b))
        state.observe(binding: b, peerCode: "nice_word")
        let open = try XCTUnwrap(state.receipt(for: b))
        XCTAssertEqual(state.visiblePreset(for: open), .niceWord)
        XCTAssertFalse(state.isQuiet(for: open.scope))
        XCTAssertTrue(state.setQuiet(true, expected: open, current: open))
        let quiet = try XCTUnwrap(state.receipt(for: b))
        XCTAssertTrue(state.isQuiet(for: quiet.scope))
        XCTAssertNil(state.visiblePreset(for: quiet))
        XCTAssertNil(state.visiblePreset(for: open))
        state.observe(binding: b, peerCode: "good_game")
        XCTAssertNil(state.visiblePreset(for: quiet))
        XCTAssertTrue(state.setQuiet(false, expected: quiet, current: quiet))
        let unmuted = try XCTUnwrap(state.receipt(for: b))
        XCTAssertNil(state.visiblePreset(for: unmuted))
        state.observe(binding: b, peerCode: "good_game")
        XCTAssertNil(state.visiblePreset(for: unmuted))
        state.observe(binding: b, peerCode: "thinking")
        XCTAssertEqual(state.visiblePreset(for: unmuted), .thinking)
    }

    func testStaleQueuedToggleCannotAffectCurrentControlGeneration() throws {
        let b = binding()
        var state = DuelQuietPresentation()
        state.observe(binding: b, peerCode: nil)
        let first = try XCTUnwrap(state.receipt(for: b))
        XCTAssertFalse(state.setQuiet(true, expected: first, current: nil))
        XCTAssertTrue(state.setQuiet(true, expected: first, current: first))
        let second = try XCTUnwrap(state.receipt(for: b))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(state.setQuiet(false, expected: first, current: second))
        XCTAssertFalse(state.setQuiet(false, expected: first, current: first))
        XCTAssertTrue(state.isQuiet(for: second.scope))
        XCTAssertTrue(state.setQuiet(false, expected: second, current: second))
        let third = try XCTUnwrap(state.receipt(for: b))
        XCTAssertFalse(state.setQuiet(true, expected: first, current: third))
        XCTAssertFalse(state.setQuiet(true, expected: second, current: third))
        XCTAssertFalse(state.isQuiet(for: third.scope))
    }

    func testTemporarySuspensionPreservesSameMatchQuietAndFencesOldBinding() throws {
        let b = binding()
        var state = DuelQuietPresentation()
        state.observe(binding: b, peerCode: "nice_word")
        let initial = try XCTUnwrap(state.receipt(for: b))
        XCTAssertTrue(state.setQuiet(true, expected: initial, current: initial))
        let oldQuiet = try XCTUnwrap(state.receipt(for: b))
        state.suspendPresentation()
        XCTAssertNil(state.receipt(for: b))
        XCTAssertNil(state.visiblePreset(for: oldQuiet))
        XCTAssertFalse(state.setQuiet(false, expected: oldQuiet, current: oldQuiet))
        let next = rebound(b)
        XCTAssertNil(state.receipt(for: next))
        state.observe(binding: next, peerCode: "nice_word")
        let current = try XCTUnwrap(state.receipt(for: next))
        XCTAssertTrue(state.isQuiet(for: current.scope))
        XCTAssertNil(state.receipt(for: b))
        XCTAssertFalse(state.setQuiet(false, expected: oldQuiet, current: current))
        XCTAssertTrue(state.setQuiet(false, expected: current, current: current))
        let open = try XCTUnwrap(state.receipt(for: next))
        state.observe(binding: next, peerCode: "nice_word")
        XCTAssertNil(state.visiblePreset(for: open))
        state.observe(binding: next, peerCode: "good_game")
        XCTAssertEqual(state.visiblePreset(for: open), .goodGame)
    }

    func testOnlyApprovedExactPresetCodesCanBecomeVisible() throws {
        let b = binding()
        var state = DuelQuietPresentation()
        state.observe(binding: b, peerCode: "nice_word")
        let r = try XCTUnwrap(state.receipt(for: b))
        XCTAssertEqual(state.visiblePreset(for: r), .niceWord)
        for unknown in ["rematch", "free text", "Nice_word", "good_game\n", " nice_word", ""] {
            state.observe(binding: b, peerCode: unknown)
            XCTAssertNil(state.visiblePreset(for: r))
            state.observe(binding: b, peerCode: "nice_word")
            XCTAssertNil(state.visiblePreset(for: r)) // Unknown did not reset old evidence.
        }
        state.observe(binding: b, peerCode: nil)
        state.observe(binding: b, peerCode: "nice_word")
        XCTAssertEqual(state.visiblePreset(for: r), .niceWord)
    }

    func testDifferentMatchOwnerVisitOrServerGenerationNeverRemintsPresentation() throws {
        let b = binding()
        var state = DuelQuietPresentation()
        state.observe(binding: b, peerCode: "good_game")
        let r = try XCTUnwrap(state.receipt(for: b))
        XCTAssertTrue(state.setQuiet(true, expected: r, current: r))
        for other in [
            rebound(b, owner: owner()), rebound(b, visit: UUID()),
            rebound(b, match: "other-room"),
            rebound(b, generation: "123e4567-e89b-42d3-a456-426614174001"),
            rebound(b, participant: "other-player"),
        ] {
            state.observe(binding: other, peerCode: "thinking")
            XCTAssertNil(state.receipt(for: other))
            XCTAssertNil(state.receipt(for: b))
            XCTAssertTrue(state.isQuiet(for: r.scope))
            XCTAssertNil(state.visiblePreset(for: r))
        }
        var newVisit = DuelQuietPresentation()
        let other = rebound(b, visit: UUID())
        newVisit.observe(binding: other, peerCode: "thinking")
        let fresh = try XCTUnwrap(newVisit.receipt(for: other))
        XCTAssertFalse(newVisit.isQuiet(for: fresh.scope))
        XCTAssertEqual(newVisit.visiblePreset(for: fresh), .thinking)
    }
}
