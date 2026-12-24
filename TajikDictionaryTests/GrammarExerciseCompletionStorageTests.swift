import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class GrammarExerciseCompletionStorageTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: GrammarTopicProgressRecord.self, DailyStudyLog.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testAbsentModalityPreservesPriorMasteryIncludingZero() {
        let noEvidence = GrammarExerciseMastery.ratio(indices: [], grades: [0: true])
        XCTAssertNil(noEvidence)
        XCTAssertNil(GrammarExerciseMastery.ratio(indices: [0, 1], grades: [0: true]))
        XCTAssertEqual(GrammarExerciseMastery.practice(0, noEvidence), 0)
        XCTAssertEqual(GrammarExerciseMastery.review(0.9, noEvidence), 0.9)
        XCTAssertEqual(GrammarExerciseMastery.test(0.2, noEvidence), 0.2)
        let receptive = GrammarExerciseMastery.ratio(indices: [0, 1], grades: [0: true, 1: false])
        XCTAssertEqual(receptive, 0.5)
        XCTAssertEqual(GrammarExerciseMastery.practice(0, receptive), 0.375)
        XCTAssertEqual(GrammarExerciseMastery.review(0.25, receptive), 0.375)
        XCTAssertEqual(GrammarExerciseMastery.test(0.2, receptive), 0.5)
    }

    func testMissingFSRSTopicDoesNotCreatePassOrDailyXP() throws {
        let store = try container()
        XCTAssertThrowsError(try GrammarExerciseCompletionStorage.commit(in: store, current: { true }) { writer in
            _ = try GrammarExerciseCompletionStorage.addDailyXP(15, now: .now, context: writer)
            let topic = try GrammarExerciseCompletionStorage.topic(in: writer, id: "synthetic-missing",
                unit: "unit", level: "A2", requireExisting: true)
            return [GrammarExerciseCompletionStorage.verifyTopic(topic)]
        })
        let reader = ModelContext(store)
        XCTAssertTrue(try reader.fetch(FetchDescriptor<GrammarTopicProgressRecord>()).isEmpty)
        XCTAssertTrue(try reader.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
    }

    func testCurrentOwnerReceivesExactTopicAndDailyXPReadback() throws {
        let store = try container()
        let now = Date(timeIntervalSinceReferenceDate: 25_000)
        let initial = ModelContext(store)
        initial.insert(GrammarTopicProgressRecord(topicId: "synthetic", unitId: "unit", levelId: "A2",
            passed: true, receptiveMastery: 0.25, productiveMastery: 0.9))
        try initial.save()
        try GrammarExerciseCompletionStorage.commit(in: store, current: { true }) { writer in
            let topic = try GrammarExerciseCompletionStorage.topic(in: writer, id: "synthetic",
                unit: "unit", level: "A2", requireExisting: true)
            topic.receptiveMastery = GrammarExerciseMastery.review(topic.receptiveMastery, 0.5)
            topic.productiveMastery = GrammarExerciseMastery.review(topic.productiveMastery, nil)
            topic.updatedAt = now
            return [GrammarExerciseCompletionStorage.verifyTopic(topic),
                try GrammarExerciseCompletionStorage.addDailyXP(15, now: now, context: writer)]
        }
        let read = ModelContext(store)
        let topic = try XCTUnwrap(read.fetch(FetchDescriptor<GrammarTopicProgressRecord>()).first)
        XCTAssertTrue(topic.passed)
        XCTAssertEqual(topic.receptiveMastery, 0.375)
        XCTAssertEqual(topic.productiveMastery, 0.9)
        let log = try XCTUnwrap(read.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(log.xpEarned, 15)
        XCTAssertEqual(log.roundsCompleted, 1)
    }

    func testOwnerRevokedBeforeSaveRollsBackPreparedRows() throws {
        let store = try container()
        var current = true
        XCTAssertThrowsError(try GrammarExerciseCompletionStorage.commit(in: store, current: { current }) { writer in
            let row = try GrammarExerciseCompletionStorage.topic(in: writer, id: "synthetic",
                unit: "unit", level: "A2", requireExisting: false)
            row.passed = true
            current = false
            return [GrammarExerciseCompletionStorage.verifyTopic(row)]
        })
        XCTAssertTrue(try ModelContext(store).fetch(FetchDescriptor<GrammarTopicProgressRecord>()).isEmpty)
    }

    func testLoadSeedIsConsumedOnlyOnceUntilExplicitRetirementAndRetry() throws {
        var gate = GrammarExerciseLoadAdmission()
        let repo = NSObject()
        let route = GrammarExerciseRouteKey(scope: "practice", target: "A2-U1-T1-P1",
                                             repository: ObjectIdentifier(repo))
        let first = try XCTUnwrap(gate.consume(0, route: route))
        XCTAssertNil(gate.consume(0, route: route)) // reappearance / .task rerun
        XCTAssertNil(gate.consume(1, route: route)) // cannot mint successor before retiring current
        XCTAssertTrue(gate.retire(first))
        XCTAssertNil(gate.consume(0, route: route)) // retirement is not permission to replay
        let second = try XCTUnwrap(gate.consume(1, route: route))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertFalse(gate.retire(first)) // stale Retake or dismissal cannot retire successor
        XCTAssertNil(gate.consume(1, route: route))
        XCTAssertEqual(gate.current, second)
        XCTAssertTrue(gate.retire(second))
        XCTAssertNil(gate.consume(0, route: route)) // delayed old task cannot reopen an earlier seed
        XCTAssertNil(gate.consume(1, route: route))
    }

    func testDelayedRoundVisitQuestionAndRouteActionsAreDenied() throws {
        var gate = GrammarExerciseLoadAdmission()
        let repo = NSObject()
        let otherRepo = NSObject()
        let route = GrammarExerciseRouteKey(scope: "topic_test", target: "A2-U1-T1",
                                             repository: ObjectIdentifier(repo))
        let otherTarget = GrammarExerciseRouteKey(scope: route.scope, target: "A2-U1-T2",
                                                   repository: route.repository)
        let otherSource = GrammarExerciseRouteKey(scope: route.scope, target: route.target,
                                                   repository: ObjectIdentifier(otherRepo))
        let first = try XCTUnwrap(gate.consume(0, route: route))
        let visit = UUID()
        let resumedVisit = UUID()
        XCTAssertTrue(gate.admits(first, route: route, seed: 0, renderedVisit: visit,
                                  currentVisit: visit, renderedIndex: 1, currentIndex: 1))
        XCTAssertFalse(gate.admits(first, route: route, seed: 0, renderedVisit: visit,
                                   currentVisit: visit, renderedIndex: 0, currentIndex: 1))
        XCTAssertFalse(gate.admits(first, route: route, seed: 0, renderedVisit: visit,
                                   currentVisit: resumedVisit, renderedIndex: 1, currentIndex: 1))
        XCTAssertFalse(gate.admits(first, route: otherTarget, seed: 0, renderedVisit: visit,
                                   currentVisit: visit, renderedIndex: 1, currentIndex: 1))
        XCTAssertFalse(gate.admits(first, route: otherSource, seed: 0, renderedVisit: visit,
                                   currentVisit: visit, renderedIndex: nil, currentIndex: 1))
        XCTAssertFalse(gate.admits(first, route: route, seed: 1, renderedVisit: visit,
                                   currentVisit: visit, renderedIndex: nil, currentIndex: 1))
        XCTAssertTrue(gate.retire(first))
        XCTAssertFalse(gate.admits(first, route: route, seed: 0, renderedVisit: visit,
                                   currentVisit: visit, renderedIndex: 1, currentIndex: 1))
        XCTAssertNil(gate.consume(1, route: otherTarget))
        let second = try XCTUnwrap(gate.consume(1, route: route))
        XCTAssertFalse(gate.admits(first, route: route, seed: 1, renderedVisit: resumedVisit,
                                   currentVisit: resumedVisit, renderedIndex: 1, currentIndex: 1))
        XCTAssertTrue(gate.admits(second, route: route, seed: 1, renderedVisit: resumedVisit,
                                  currentVisit: resumedVisit, renderedIndex: 0, currentIndex: 0))
    }

    func testDueReviewRejectsEarlyOrChangedTopicRevision() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let row = GrammarTopicProgressRecord(topicId: "synthetic", unitId: "unit", levelId: "A2",
            passed: true, receptiveMastery: 0.4, productiveMastery: 0.9,
            nextReviewAt: now.addingTimeInterval(-1), updatedAt: now.addingTimeInterval(-2))
        let captured = GrammarExerciseCompletionStorage.TopicSnapshot(row)
        XCTAssertTrue(GrammarExerciseCompletionStorage.currentDue(captured, record: row, now: now))
        row.updatedAt = now
        XCTAssertFalse(GrammarExerciseCompletionStorage.currentDue(captured, record: row, now: now))
        row.nextReviewAt = now.addingTimeInterval(1)
        let future = GrammarExerciseCompletionStorage.TopicSnapshot(row)
        XCTAssertFalse(GrammarExerciseCompletionStorage.currentDue(future, record: row, now: now))
        row.nextReviewAt = nil
        let missing = GrammarExerciseCompletionStorage.TopicSnapshot(row)
        XCTAssertFalse(GrammarExerciseCompletionStorage.currentDue(missing, record: row, now: now))
    }

    func testCoachRequestRequiresExactCurrentAttemptRoundVisitInputAndEntitlement() throws {
        let repo = NSObject()
        let route = GrammarExerciseRouteKey(scope: "practice", target: "A2-U1-T1-P4", repository: ObjectIdentifier(repo))
        let round = GrammarExerciseRoundToken(route: route, seed: 0, id: UUID())
        let visit = UUID(), input = UUID(), id = UUID()
        let request = GrammarCoachRequest(id: id, round: round, visit: visit, index: 1,
            inputRevision: input, text: "fixture", language: "tg")
        XCTAssertTrue(request.matches(activeID: id, round: round, visit: visit, index: 1,
            inputRevision: input, text: "fixture", language: "tg", entitled: true))
        let invalid: [(UUID?, GrammarExerciseRoundToken?, UUID, Int, UUID, String, String, Bool)] = [
            (nil, round, visit, 1, input, "fixture", "tg", true),
            (UUID(), round, visit, 1, input, "fixture", "tg", true), // stale attempt
            (id, nil, visit, 1, input, "fixture", "tg", true),
            (id, .init(route: route, seed: 1, id: UUID()), visit, 1, input, "fixture", "tg", true),
            (id, round, UUID(), 1, input, "fixture", "tg", true),
            (id, round, visit, 2, input, "fixture", "tg", true),
            (id, round, visit, 1, UUID(), "fixture", "tg", true), // A→B→A
            (id, round, visit, 1, input, "changed", "tg", true),
            (id, round, visit, 1, input, "fixture", "ru", true),
            (id, round, visit, 1, input, "fixture", "tg", false),
        ]
        for (active, currentRound, currentVisit, index, revision, text, language, entitled) in invalid {
            XCTAssertFalse(request.matches(activeID: active, round: currentRound, visit: currentVisit,
                index: index, inputRevision: revision, text: text, language: language, entitled: entitled))
        }
        let equivalent = GrammarCoachRequest(id: id, round: round, visit: visit, index: 1,
            inputRevision: input, text: "\u{00e9}", language: "tg")
        XCTAssertFalse(equivalent.matches(activeID: id, round: round, visit: visit, index: 1,
            inputRevision: input, text: "e\u{0301}", language: "tg", entitled: true))
    }

}
