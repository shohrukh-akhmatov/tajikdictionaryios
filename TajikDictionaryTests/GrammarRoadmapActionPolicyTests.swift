import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class GrammarRoadmapActionPolicyTests: XCTestCase {
    private typealias Topic = GrammarRoadmapActionPolicy.TopicIdentity
    private func topic(_ id: String, unit: String = "unit", level: String = "A0") -> Topic {
        .init(topicID: id, unitID: unit, levelID: level)
    }
    private var available: [Topic] { [topic("A"), topic("B"), topic("C")] }

    private func snapshot(_ due: [Topic], all: [Topic]? = nil) -> GrammarRoadmapActionPolicy.ReviewSnapshot {
        GrammarRoadmapActionPolicy.reviewSnapshot(due: due, allRows: all ?? due, available: available)
    }

    func testReviewOnlyOpensCurrentRenderedNonemptyDueList() {
        let a = snapshot([topic("A")]), b = snapshot([topic("B")])
        let ab = snapshot([topic("A"), topic("B")]), ba = snapshot([topic("B"), topic("A")])
        let empty = snapshot([])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: empty))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: empty, current: empty))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: b))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ab, current: ba))
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: a), "A")
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: ab, current: ab), "interleaved")
    }

    func testUnknownOrDuplicateStoredRowsNeverCreateAnUnavailableReviewTarget() {
        let absent = snapshot([topic("old-topic")])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: absent, current: absent))
        let mixed = snapshot([topic("old-topic"), topic("B"), topic("C")])
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: mixed, current: mixed), "B")
        let duplicate = snapshot([topic("C"), topic("C"), topic("A")])
        XCTAssertEqual(duplicate.actionable, ["A"])
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: duplicate, current: duplicate), "A")
        let ambiguousOnly = snapshot([topic("C"), topic("C")])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ambiguousOnly, current: ambiguousOnly))
    }

    func testNonDueDuplicateAndWrongCourseIdentityAreExcluded() {
        let a = topic("A"), b = topic("B"), c = topic("C")
        let old = snapshot([a, b], all: [a, b])
        // A duplicate need not itself be due; a writer still cannot uniquely
        // identify A by its topic ID in the physical store.
        let changed = snapshot([a, b], all: [a, a, b])
        XCTAssertEqual(changed.actionable, ["B"])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: old, current: changed))
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: changed, current: changed), "B")
        let wrongUnit = topic("C", unit: "obsolete"), wrongLevel = topic("A", level: "B2")
        let wrong = snapshot([wrongUnit, wrongLevel, b])
        XCTAssertEqual(wrong.actionable, ["B"])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: snapshot([c]), current: snapshot([wrongUnit])))
    }

    func testCanonicalEquivalentStoredRowsAreAmbiguousNotSubstituted() {
        let composed = topic("\u{00E9}"), decomposed = topic("e\u{0301}")
        let proof = GrammarRoadmapActionPolicy.reviewSnapshot(due: [composed],
            allRows: [composed, decomposed], available: [composed])
        XCTAssertTrue(proof.actionable.isEmpty)
        let alias = GrammarRoadmapActionPolicy.reviewSnapshot(due: [decomposed],
            allRows: [decomposed], available: [composed])
        XCTAssertTrue(alias.actionable.isEmpty)
    }

    func testWeakRecommendationsUseOnlyExactAvailableCurriculumIDsWithoutChangingInput() {
        let source = ["old-unit", "unit-B", "unit-A", "unit-B", "e\u{0301}"]
        let before = source
        XCTAssertEqual(GrammarRoadmapActionPolicy.actionableIDs(source,
            available: ["unit-A", "unit-B", "\u{00E9}"]), ["unit-B", "unit-A"])
        XCTAssertEqual(source, before)
        XCTAssertTrue(GrammarRoadmapActionPolicy.actionableIDs(["unknown"],
            available: ["unit-A"]).isEmpty)
    }

    @MainActor
    func testPersonalGrammarRowsMustBelongToTheMountedContextAndRemainLive() throws {
        let container = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let mounted = ModelContext(container), foreign = ModelContext(container)
        mounted.autosaveEnabled = false
        foreign.autosaveEnabled = false
        let a = GrammarTopicProgressRecord(topicId: "a", unitId: "unit", levelId: "A0")
        let b = GrammarTopicProgressRecord(topicId: "b", unitId: "unit", levelId: "A0")
        let test = GrammarTestAttemptRecord(scope: "level", targetId: "A0", scorePct: 100,
            correctCount: 1, totalCount: 1, passed: true)
        mounted.insert(a)
        foreign.insert(b)
        foreign.insert(test)
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([a], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([a, b], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([test], context: mounted))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([test], context: foreign))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([GrammarTopicProgressRecord](), context: mounted))
        try mounted.save()
        mounted.delete(a)
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([a], context: mounted))
    }

    @MainActor
    func testLegacyPassAndDueRemainStoredButOnlyGenuineTopicPassOffersReview() throws {
        let container = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(container)
        ctx.autosaveEnabled = false
        let now = Date(timeIntervalSince1970: 2_000_000)
        let oldDue = now.addingTimeInterval(-60)
        let legacy = GrammarTopicProgressRecord(topicId: "A", unitId: "unit", levelId: "A0",
            lessonStageMask: 7, bestScorePct: 100, passed: true, testedOut: true, nextReviewAt: oldDue)
        ctx.insert(legacy)
        ctx.insert(GrammarTestAttemptRecord(scope: "level", targetId: "A", scorePct: 100,
            correctCount: 1, totalCount: 1, passed: true))
        ctx.insert(GrammarTestAttemptRecord(scope: "topic", targetId: "B", scorePct: 100,
            correctCount: 1, totalCount: 1, passed: true))
        ctx.insert(GrammarTestAttemptRecord(scope: "topic", targetId: "A", scorePct: 50,
            correctCount: 1, totalCount: 2, passed: false))
        try ctx.save()
        let reader = ModelContext(container)
        reader.autosaveEnabled = false
        let original = try XCTUnwrap(try GrammarRecordedEvidence.readRows(in: reader, targets: [topic("A")]).first)
        let before = GrammarExerciseCompletionStorage.TopicSnapshot(original)
        let target = GrammarRecordedEvidence.Target(.topic, "A")
        let failed = try GrammarRecordedEvidence.read(target, in: reader)
        XCTAssertEqual(failed.bestScorePct, 50)
        XCTAssertTrue(failed.hasRecordedAttempt)
        XCTAssertFalse(failed.passed)
        XCTAssertFalse(GrammarRecordedEvidence.isDue(original, now: now, earnedPass: failed.passed))
        XCTAssertTrue(try GrammarRecordedEvidence.hasPass(.init(.level, "A"), in: reader))
        XCTAssertFalse(GrammarRecordedEvidence.shouldScheduleAfterTest(priorEarned: failed.passed, passed: false))
        XCTAssertFalse(reader.hasChanges)
        XCTAssertEqual(GrammarExerciseCompletionStorage.TopicSnapshot(original), before)

        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        writer.insert(GrammarTestAttemptRecord(scope: "topic", targetId: "A", scorePct: 80,
            correctCount: 4, totalCount: 5, passed: true))
        try writer.save()
        let verified = ModelContext(container)
        verified.autosaveEnabled = false
        let exact = try XCTUnwrap(try GrammarRecordedEvidence.readRows(in: verified, targets: [topic("A")]).first)
        let earned = try GrammarRecordedEvidence.read(target, in: verified)
        XCTAssertTrue(earned.passed)
        XCTAssertTrue(earned.hasRecordedAttempt)
        XCTAssertEqual(earned.bestScorePct, 80)
        XCTAssertTrue(GrammarRecordedEvidence.isDue(exact, now: now, earnedPass: earned.passed))
        XCTAssertEqual(GrammarRecordedEvidence.sortedDue([exact], now: now, evidence: [target: earned]).count, 1)
        XCTAssertTrue(GrammarRecordedEvidence.shouldScheduleAfterTest(priorEarned: earned.passed, passed: false))
        XCTAssertTrue(GrammarRecordedEvidence.shouldScheduleAfterTest(priorEarned: false, passed: true))
        XCTAssertEqual(GrammarExerciseCompletionStorage.TopicSnapshot(exact), before)
        XCTAssertFalse(verified.hasChanges)
    }

    func testReviewReceiptCannotSurviveOrdinaryVisitOrForegroundRetirement() {
        let visit = UUID(), revision = UUID(), receipt = UUID()
        func admitted(_ visible: Bool, _ currentVisit: UUID?, _ retirement: UUID?,
                      _ currentRevision: UUID? = nil, _ foreground: Bool = true) -> Bool {
            GrammarRoadmapActionPolicy.admitsReviewReceipt(expectedVisit: visit, currentVisit: currentVisit,
                visible: visible, receiptID: receipt, ownPresentationRetirementID: retirement,
                expectedRevision: revision, currentRevision: currentRevision ?? revision, foreground: foreground)
        }
        XCTAssertTrue(admitted(true, visit, nil))
        XCTAssertFalse(admitted(true, UUID(), receipt))
        XCTAssertFalse(admitted(false, nil, nil))
        XCTAssertFalse(admitted(false, nil, UUID()))
        XCTAssertTrue(admitted(false, nil, receipt))
        XCTAssertFalse(admitted(false, nil, receipt, UUID()))
        XCTAssertFalse(admitted(false, nil, receipt, revision, false))
    }

    @MainActor
    func testAmbiguousPriorHistoryAbortsFailedRetestBeforeAnySavedMutation() throws {
        let store = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(store)
        ctx.autosaveEnabled = false
        let now = Date(timeIntervalSince1970: 2_000_000)
        let old = GrammarTopicProgressRecord(topicId: "A", unitId: "unit", levelId: "A0",
            lessonStageMask: 15, bestScorePct: 80, passed: true, testedOut: true,
            receptiveMastery: 0.6, productiveMastery: 0.7, stabilityDays: 8.5, difficulty: 4.2,
            repetitions: 6, lapses: 2, lastReviewedAt: now.addingTimeInterval(-86_400),
            nextReviewAt: now, weakTargetsJson: "[1]", updatedAt: now)
        ctx.insert(old)
        ctx.insert(GrammarTestAttemptRecord(id: "genuine", scope: "topic", targetId: "A", scorePct: 80,
            correctCount: 4, totalCount: 5, passed: true))
        try ctx.save()
        let target = GrammarRecordedEvidence.Target(.topic, "A")
        let before = GrammarExerciseCompletionStorage.TopicSnapshot(old)
        let clean = try GrammarRecordedEvidence.readForTopicRetest(target, in: ModelContext(store))
        XCTAssertTrue(clean.passed)
        XCTAssertEqual(clean.bestScorePct, 80)

        // Both a numerically admitted malformed high score and a row which
        // the bounded UI predicate would filter entirely must block mutation.
        for (id, score, correct, total) in [("ratio", 100, 1, 2), ("filtered", 101, 0, 0)] {
            let corrupt = ModelContext(store)
            corrupt.autosaveEnabled = false
            corrupt.insert(GrammarTestAttemptRecord(id: id, scope: "topic", targetId: "A",
                scorePct: score, correctCount: correct, totalCount: total, passed: true))
            try corrupt.save()
            var reachedMutation = false
            XCTAssertThrowsError(try GrammarExerciseCompletionStorage.commit(in: store, current: { true }) { writer in
                // Same strict admission used before a new topic-test insert
                // and scheduler update in the actual completion transaction.
                _ = try GrammarRecordedEvidence.readForTopicRetest(target, in: writer)
                reachedMutation = true
                let row = try GrammarExerciseCompletionStorage.topic(in: writer, id: "A", unit: "unit",
                    level: "A0", requireExisting: true)
                row.stabilityDays = 0
                row.nextReviewAt = nil
                writer.insert(GrammarTestAttemptRecord(id: "failed-retest", scope: "topic", targetId: "A",
                    scorePct: 0, correctCount: 0, totalCount: 1, passed: false))
                return [GrammarExerciseCompletionStorage.verifyTopic(row)]
            })
            XCTAssertFalse(reachedMutation)
            let reader = ModelContext(store)
            let unchanged = try XCTUnwrap(try GrammarRecordedEvidence.readRows(in: reader, targets: [topic("A")]).first)
            XCTAssertEqual(GrammarExerciseCompletionStorage.TopicSnapshot(unchanged), before)
            let failedID = "failed-retest"
            let failed = FetchDescriptor<GrammarTestAttemptRecord>(predicate: #Predicate { $0.id == failedID })
            XCTAssertTrue(try reader.fetch(failed).isEmpty)
        }

        // The strict query can still distinguish a true empty target from
        // one containing only a row that the UI filters out.
        let other = GrammarRecordedEvidence.Target(.topic, "B")
        let empty = try GrammarRecordedEvidence.readForTopicRetest(other, in: ModelContext(store))
        XCTAssertFalse(empty.hasRecordedAttempt)
        XCTAssertFalse(empty.passed)
        let invalid = ModelContext(store)
        invalid.autosaveEnabled = false
        invalid.insert(GrammarTestAttemptRecord(scope: "topic", targetId: "B", scorePct: -1,
            correctCount: -1, totalCount: 0, passed: false))
        try invalid.save()
        let filteredReader = ModelContext(store)
        XCTAssertFalse(try GrammarRecordedEvidence.read(other, in: filteredReader).hasRecordedAttempt)
        XCTAssertThrowsError(try GrammarRecordedEvidence.readForTopicRetest(other, in: filteredReader))
    }

    @MainActor
    func testMalformedRecordedPassCannotProveAMatchingLevelOrTopic() throws {
        let store = try ModelContainer(for: GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = ModelContext(store)
        ctx.autosaveEnabled = false
        for scope in ["topic", "level"] {
            ctx.insert(GrammarTestAttemptRecord(scope: scope, targetId: "A", scorePct: 100,
                correctCount: 1, totalCount: 2, passed: true))
            ctx.insert(GrammarTestAttemptRecord(scope: scope, targetId: "other", scorePct: 100,
                correctCount: 1, totalCount: 1, passed: true))
        }
        try ctx.save()
        let reader = ModelContext(store)
        XCTAssertFalse(try GrammarRecordedEvidence.hasPass(.init(.topic, "A"), in: reader))
        XCTAssertFalse(try GrammarRecordedEvidence.hasPass(.init(.level, "A"), in: reader))
        let invalid = try GrammarRecordedEvidence.read(.init(.topic, "A"), in: reader)
        XCTAssertEqual(invalid.bestScorePct, 0)
        XCTAssertFalse(invalid.hasRecordedAttempt)
        XCTAssertTrue(try GrammarRecordedEvidence.hasPass(.init(.level, "other"), in: reader))
        XCTAssertFalse(reader.hasChanges)
    }

}
