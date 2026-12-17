import Foundation
import XCTest
@testable import TajikDictionary

final class BasicCategoryHintScopeTests: XCTestCase {
    private let learner = BasicCategoryHintScope.Learner(profileID: "A", practiceSessionID: UUID(), studyMode: .tjEn)

    private func permits(_ captured: BasicCategoryHintScope, _ current: BasicCategoryHintScope,
                         round: BasicCategoryHintScope.Learner?, visible: Bool = true, loading: Bool = false,
                         answering: Bool = true, finished: Bool = false, hint: String? = nil) -> Bool {
        captured.canPresent(current: current, roundLearner: round, viewVisible: visible, loading: loading,
                            answering: answering, roundFinished: finished, existingHint: hint)
    }

    func testFreshAnsweringScopeCanPresentOnlyBeforeAnyHintIsVisible() {
        let scope = BasicCategoryHintScope(exerciseID: UUID(), entryID: 42, challenge: .typing, learner: learner)
        XCTAssertTrue(permits(scope, scope, round: learner))
        for shown in ["Existing category hint", "Existing context clue", "Existing letter clue"] {
            XCTAssertFalse(permits(scope, scope, round: learner, hint: shown))
        }
        XCTAssertFalse(permits(scope, scope, round: learner, answering: false))
        XCTAssertFalse(permits(scope, scope, round: learner, finished: true))
    }

    func testStaleScopeRejectsSameIDChallengeAndExerciseChanges() {
        let captured = BasicCategoryHintScope(exerciseID: UUID(), entryID: 42, challenge: .typing, learner: learner)
        let changed: [BasicCategoryHintScope] = [
            .init(exerciseID: captured.exerciseID, entryID: 42, challenge: .multipleChoice, learner: learner),
            .init(exerciseID: UUID(), entryID: 42, challenge: .typing, learner: learner),
            .init(exerciseID: captured.exerciseID, entryID: 43, challenge: .typing, learner: learner),
        ]
        for live in changed {
            XCTAssertFalse(permits(captured, live, round: learner))
        }
    }

    func testHiddenLoadingOrInvalidatedRoundCannotShowAClue() {
        let scope = BasicCategoryHintScope(exerciseID: UUID(), entryID: 42, challenge: .typing, learner: learner)
        XCTAssertFalse(permits(scope, scope, round: learner, visible: false))
        XCTAssertFalse(permits(scope, scope, round: learner, loading: true))
        XCTAssertFalse(permits(scope, scope, round: nil))
    }

    func testOldCallbackAndOldQueueCannotAdoptAnotherProfileModeOrActivation() {
        let old = BasicCategoryHintScope(exerciseID: UUID(), entryID: 42, challenge: .typing, learner: learner)
        let changedLearners: [BasicCategoryHintScope.Learner] = [
            .init(profileID: "B", practiceSessionID: learner.practiceSessionID, studyMode: .tjEn),
            .init(profileID: "A", practiceSessionID: learner.practiceSessionID, studyMode: .tjRu),
            .init(profileID: "A", practiceSessionID: UUID(), studyMode: .tjEn),
        ]
        for current in changedLearners {
            let rerendered = BasicCategoryHintScope(
                exerciseID: old.exerciseID, entryID: old.entryID, challenge: old.challenge, learner: current
            )
            XCTAssertFalse(permits(old, rerendered, round: learner))
            XCTAssertFalse(permits(rerendered, rerendered, round: learner))
            XCTAssertTrue(permits(rerendered, rerendered, round: current))
        }
    }
}
