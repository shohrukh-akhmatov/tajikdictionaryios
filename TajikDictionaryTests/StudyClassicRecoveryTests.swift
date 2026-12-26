import Foundation
import XCTest
@testable import TajikDictionary

final class StudyClassicRecoveryTests: XCTestCase {
    private let objects = (0..<4).map { _ in NSObject() }
    private let visit = UUID(), generation = UUID(), activation = UUID(), session = UUID()
    private let card = StudyCard(entryId: 12, language: .tajik, headword: "калима", preview: "word")

    private func scope(visit: UUID? = nil, generation: UUID? = nil, activation: UUID? = nil,
                       session: UUID? = nil, mode: DictionaryMode = .tjEn,
                       repository: ObjectIdentifier? = nil) -> StudyClassicRecoveryScope {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: "learner",
            createdAtMs: 1, kind: .adult, activation: activation ?? self.activation,
            contextID: ObjectIdentifier(objects[1]), containerID: ObjectIdentifier(objects[2]))
        return .init(origin: .init(owner: owner, practiceSessionID: session ?? self.session, mode: mode),
            repositoryID: repository ?? ObjectIdentifier(objects[3]), visit: visit ?? self.visit,
            generation: generation ?? self.generation)
    }

    private func token(index: Int = 0, card: StudyCard? = nil) -> StudyReviewToken {
        .init(visit: visit, generation: generation, index: index, card: card ?? self.card)
    }

    func testUnknownOrNotAttemptedGradeRequiresExplicitSameScopeOptInAndNeverReopensWrites() {
        for failure in [StudyClassicRecoveryReceipt.Failure.notAttempted, .unconfirmed] {
            var state = StudyClassicRecoveryState()
            let mounted = scope(), failed = token()
            let receipt = StudyClassicRecoveryReceipt(scope: mounted, token: failed, failure: failure)
            XCTAssertTrue(state.allowsRecording)
            XCTAssertFalse(state.admitsPracticeOnly(current: mounted))
            XCTAssertTrue(state.offer(receipt, current: mounted, token: failed))
            XCTAssertFalse(state.allowsRecording)
            XCTAssertFalse(state.admitsPracticeOnly(current: mounted))
            XCTAssertEqual(state.offered, receipt)
            XCTAssertTrue(state.accept(receipt, current: mounted, token: failed))
            XCTAssertTrue(state.admitsPracticeOnly(current: mounted))
            XCTAssertFalse(state.allowsRecording)
            XCTAssertFalse(state.accept(receipt, current: mounted, token: failed))
            XCTAssertFalse(state.offer(receipt, current: mounted, token: failed))
            state.retire()
            XCTAssertFalse(state.admitsPracticeOnly(current: mounted))
            XCTAssertFalse(state.allowsRecording, "A new visit does not restore writes after an uncertain outcome")
        }
    }

    func testOldCardOrDifferentOwnerModeSessionVisitRepositoryNeverActivatesRecovery() {
        let mounted = scope(), failed = token()
        let receipt = StudyClassicRecoveryReceipt(scope: mounted, token: failed, failure: .unconfirmed)
        for changed: StudyClassicRecoveryScope? in [
            nil, scope(visit: UUID()), scope(generation: UUID()), scope(activation: UUID()),
            scope(session: UUID()), scope(mode: .uzEn), scope(repository: ObjectIdentifier(objects[0]))
        ] {
            var state = StudyClassicRecoveryState()
            XCTAssertFalse(state.offer(receipt, current: changed, token: failed))
            XCTAssertTrue(state.offer(receipt, current: mounted, token: failed))
            XCTAssertFalse(state.accept(receipt, current: changed, token: failed))
            XCTAssertFalse(state.admitsPracticeOnly(current: changed))
            XCTAssertFalse(state.accept(receipt, current: mounted, token: token(index: 1)))
            let differentText = StudyCard(entryId: 12, language: .tajik, headword: "дигар", preview: "word")
            XCTAssertFalse(state.accept(receipt, current: mounted, token: token(card: differentText)))
        }
    }

    func testAcceptedLocalScopeCannotFollowReplacementAndBlockedStateIsSticky() {
        var state = StudyClassicRecoveryState()
        let mounted = scope(), failed = token()
        let receipt = StudyClassicRecoveryReceipt(scope: mounted, token: failed, failure: .unconfirmed)
        XCTAssertTrue(state.offer(receipt, current: mounted, token: failed))
        XCTAssertTrue(state.accept(receipt, current: mounted, token: failed))
        XCTAssertFalse(state.admitsPracticeOnly(current: scope(visit: UUID())))
        XCTAssertFalse(state.admitsPracticeOnly(current: scope(activation: UUID())))
        XCTAssertFalse(state.admitsPracticeOnly(current: scope(mode: .uzEn)))
        state.block()
        XCTAssertFalse(state.allowsRecording)
        XCTAssertFalse(state.admitsPracticeOnly(current: mounted))
        XCTAssertFalse(state.offer(receipt, current: mounted, token: failed))
    }
}
