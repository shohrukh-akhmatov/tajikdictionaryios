import SwiftData
import XCTest
@testable import TajikDictionary

final class GrammarLessonTopicAdmissionTests: XCTestCase {
    func testPrimaryActionChoosesRemainingPracticeThenMasteryWithoutFallback() {
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 0, practiceCount: 2, hasTest: true), .practice(0))
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 1 << 4, practiceCount: 2, hasTest: true), .practice(1))
        let completed = (1 << 4) | (1 << 5)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: completed, practiceCount: 2, hasTest: true), .mastery)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: completed, practiceCount: 2, hasTest: false), .none)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 0, practiceCount: 0, hasTest: true), .mastery)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 0, practiceCount: 5, hasTest: true), .none)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: -1, practiceCount: 2, hasTest: true), .none)
    }

    func testViewedStageDoesNotInventPracticeCompletion() {
        let old = 1 << 6
        XCTAssertEqual(GrammarLessonPrimaryAction.viewedStageMask(current: old, step: 2), old | (1 << 2))
        XCTAssertEqual(GrammarLessonPrimaryAction.viewedStageMask(current: old | 4, step: 2), old | 4)
        XCTAssertNil(GrammarLessonPrimaryAction.viewedStageMask(current: old, step: 4))
        XCTAssertNil(GrammarLessonPrimaryAction.viewedStageMask(current: -1, step: 0))
    }

    func testOwnerFenceRejectsUnknownReplacementAndAwayBackAfterRevocation() {
        var initiallyMissing = GrammarLessonVisitFence<String>()
        initiallyMissing.mount(observed: nil, foreground: true)
        initiallyMissing.mount(observed: "owner-a", foreground: true)
        XCTAssertFalse(initiallyMissing.allows("owner-a", observed: "owner-a", foreground: true))

        var visit = GrammarLessonVisitFence<String>()
        visit.mount(observed: "owner-a", foreground: true)
        XCTAssertTrue(visit.allows("owner-a", observed: "owner-a", foreground: true))
        XCTAssertFalse(visit.allows("owner-a", observed: "owner-b", foreground: true))
        XCTAssertFalse(visit.allows("owner-a", observed: "owner-a", foreground: false))
        visit.revoke()
        visit.mount(observed: "owner-a", foreground: true)
        XCTAssertFalse(visit.allows("owner-a", observed: "owner-a", foreground: true))
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: GrammarTopicProgressRecord.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @MainActor
    func testStageWriterCommitsExposureAndKeepsExistingMastery() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let original = GrammarTopicProgressRecord(topicId: "fixture", unitId: "unit", levelId: "level",
            lessonStageMask: 1 << 4, bestScorePct: 81, passed: true,
            receptiveMastery: 0.7, productiveMastery: 0.2)
        context.insert(original)
        try context.save()
        XCTAssertTrue(GrammarLessonStageWriter.record(context: context, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 2, stillCurrent: { true }))
        let fresh = ModelContext(container)
        let rows = try fresh.fetch(FetchDescriptor<GrammarTopicProgressRecord>())
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.lessonStageMask, (1 << 4) | (1 << 2))
        XCTAssertEqual(row.bestScorePct, 81)
        XCTAssertTrue(row.passed)
        XCTAssertEqual(row.receptiveMastery, 0.7)
        XCTAssertEqual(row.productiveMastery, 0.2)
        let stamp = row.updatedAt
        XCTAssertTrue(GrammarLessonStageWriter.record(context: fresh, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 2, stillCurrent: { true }))
        XCTAssertEqual(row.updatedAt, stamp)
    }

    @MainActor
    func testFailedSaveAndStaleOwnerBeforeSaveDoNotLeaveStageMutation() throws {
        enum FixtureError: Error { case unavailable }
        let container = try makeContainer()
        let context = ModelContext(container)
        XCTAssertFalse(GrammarLessonStageWriter.record(context: context, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 1, stillCurrent: { true }, save: { _ in throw FixtureError.unavailable }))
        XCTAssertFalse(context.hasChanges)
        XCTAssertTrue(try context.fetch(FetchDescriptor<GrammarTopicProgressRecord>()).isEmpty)
        var admissionChecks = 0
        var saves = 0
        XCTAssertFalse(GrammarLessonStageWriter.record(context: context, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 1, stillCurrent: {
                admissionChecks += 1
                return admissionChecks < 3
            }, save: { _ in saves += 1 }))
        XCTAssertEqual(saves, 0)
        XCTAssertFalse(context.hasChanges)
        XCTAssertTrue(try context.fetch(FetchDescriptor<GrammarTopicProgressRecord>()).isEmpty)
    }

    @MainActor
    func testDirtyContextAndMismatchedTopicAreHeldWithoutUnrelatedRollback() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let other = GrammarTopicProgressRecord(topicId: "other", unitId: "separate", levelId: "level")
        context.insert(other)
        XCTAssertFalse(GrammarLessonStageWriter.record(context: context, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 0, stillCurrent: { true }))
        XCTAssertTrue(context.hasChanges)
        try context.save()
        let mismatch = GrammarTopicProgressRecord(topicId: "fixture", unitId: "different", levelId: "level")
        context.insert(mismatch)
        try context.save()
        XCTAssertFalse(GrammarLessonStageWriter.record(context: context, topicID: "fixture", unitID: "unit",
            levelID: "level", step: 0, stillCurrent: { true }))
        XCTAssertEqual(mismatch.lessonStageMask, 0)
        XCTAssertEqual(mismatch.unitId, "different")
    }
}
