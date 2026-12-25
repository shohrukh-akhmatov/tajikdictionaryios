import Foundation
import XCTest
@testable import TajikDictionary

final class WordGameMistakeFeedbackTests: XCTestCase {
    private let objects = (0..<5).map { _ in NSObject() }
    private let activation = UUID(), session = UUID(), exercise = UUID(), receipt = UUID()

    private func scope(_ state: WordGameMistakeFeedbackState, attempt: String = "wrong",
                       target: String = "right", profile: String = "learner",
                       exerciseOverride: UUID? = nil, repository: Int = 3,
                       challenge: ChallengeKind = .typing) -> WordGameMistakeFeedbackScope {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: profile,
            createdAtMs: 1, kind: .adult, activation: activation, contextID: ObjectIdentifier(objects[1]),
            containerID: ObjectIdentifier(objects[2]))
        return .init(revision: state.revision, roundReceipt: receipt, exercise: exerciseOverride ?? exercise,
            owner: .init(mount: owner, learner: .init(profileID: profile, practiceSessionID: session, studyMode: .tjEn)),
            ownerProfileID: .init(profile), repositoryID: ObjectIdentifier(objects[repository]), entryID: 7,
            challenge: challenge, attempt: .init(attempt), buildTarget: .init(target),
            displayedTarget: .init(target), headword: .init("fixture"), preview: .init(target),
            posLabel: nil, hintTag: nil, example: nil, targetLanguage: .init("en"),
            presentationLanguage: .init("tg"), learnerLevel: .init("A2"))
    }

    func testRepeatedAttemptABAAndLateCompletionCannotReplaceCurrentExplanation() throws {
        var state = WordGameMistakeFeedbackState()
        let a = scope(state, attempt: "A")
        XCTAssertTrue(state.publishLocal("local A", scope: a, current: a))
        let flightA = try XCTUnwrap(state.begin(scope: a, current: a))
        XCTAssertTrue(state.isDraining)
        XCTAssertNil(state.begin(scope: a, current: a))

        state.retirePresentation()
        let b = scope(state, attempt: "B")
        XCTAssertNil(state.explanation(for: a))
        XCTAssertTrue(state.publishLocal("local B", scope: b, current: b))
        XCTAssertTrue(state.isDraining)
        XCTAssertNil(state.begin(scope: b, current: b))
        XCTAssertFalse(state.finish(flightA, response: "late A", current: b, cancelled: false))
        XCTAssertEqual(state.explanation(for: b), "local B")
        XCTAssertFalse(state.isDraining)
        let flightB = try XCTUnwrap(state.begin(scope: b, current: b))
        XCTAssertFalse(state.finish(flightA, response: "duplicate A", current: b, cancelled: false))
        XCTAssertTrue(state.isDraining)

        state.retirePresentation()
        let againA = scope(state, attempt: "A")
        XCTAssertNotEqual(againA, a)
        XCTAssertTrue(state.publishLocal("new local A", scope: againA, current: againA))
        XCTAssertNil(state.begin(scope: againA, current: againA))
        XCTAssertFalse(state.finish(flightB, response: "late B", current: againA, cancelled: false))
        XCTAssertEqual(state.explanation(for: againA), "new local A")
        let flightAgainA = try XCTUnwrap(state.begin(scope: againA, current: againA))
        XCTAssertTrue(state.finish(flightAgainA, response: "current offline A", current: againA, cancelled: false))
        XCTAssertEqual(state.explanation(for: againA), "current offline A")
        XCTAssertFalse(state.isDraining)
    }

    func testExactAttemptChoiceOwnerTargetExerciseAndRepositoryAreRequired() throws {
        var state = WordGameMistakeFeedbackState()
        let expected = scope(state, attempt: "cafe\u{301}", profile: "cafe\u{301}", challenge: .multipleChoice)
        let changed = [
            scope(state, attempt: "café", profile: "cafe\u{301}", challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", profile: "café", challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", target: "different", profile: "cafe\u{301}", challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", profile: "other", challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", profile: "cafe\u{301}", exerciseOverride: UUID(), challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", profile: "cafe\u{301}", repository: 4, challenge: .multipleChoice),
            scope(state, attempt: "cafe\u{301}", profile: "cafe\u{301}", challenge: .typing)
        ]
        for current in changed {
            XCTAssertFalse(state.publishLocal("wrong scope", scope: expected, current: current))
        }
        XCTAssertTrue(state.publishLocal("exact", scope: expected, current: expected))
        for current in changed {
            XCTAssertNil(state.explanation(for: current))
            XCTAssertNil(state.begin(scope: expected, current: current))
        }
        let flight = try XCTUnwrap(state.begin(scope: expected, current: expected))
        XCTAssertFalse(state.finish(flight, response: "not current", current: changed[0], cancelled: false))
        XCTAssertEqual(state.explanation(for: expected), "exact")
    }

    func testCloseAndCancellationReleaseOnlyTheirOwnPhysicalDrainWithoutPublishing() throws {
        var state = WordGameMistakeFeedbackState()
        let original = scope(state)
        XCTAssertTrue(state.publishLocal("local", scope: original, current: original))
        let flight = try XCTUnwrap(state.begin(scope: original, current: original))
        // Closing or backgrounding revokes presentation, not physical work.
        state.retirePresentation()
        XCTAssertNil(state.explanation(for: original))
        XCTAssertTrue(state.isDraining)
        XCTAssertFalse(state.finish(flight, response: "late", current: nil, cancelled: true))
        XCTAssertFalse(state.isDraining)
        XCTAssertNil(state.explanation(for: original))

        let replacement = scope(state, exerciseOverride: UUID())
        XCTAssertTrue(state.publishLocal("new", scope: replacement, current: replacement))
        let next = try XCTUnwrap(state.begin(scope: replacement, current: replacement))
        XCTAssertFalse(state.finish(flight, response: "old", current: replacement, cancelled: false))
        XCTAssertTrue(state.isDraining)
        XCTAssertEqual(state.explanation(for: replacement), "new")
        XCTAssertFalse(state.finish(next, response: "cancelled", current: replacement, cancelled: true))
        XCTAssertEqual(state.explanation(for: replacement), "new")
        XCTAssertFalse(state.isDraining)
    }
}
