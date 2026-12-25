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
        let p1ThroughP3 = (1 << 4) | (1 << 5) | (1 << 6)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: p1ThroughP3, practiceCount: 4, hasTest: true, optionalLockedStage: 3), .mastery)
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: p1ThroughP3, practiceCount: 4, hasTest: true), .practice(3))
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 1 << 4, practiceCount: 4, hasTest: true, optionalLockedStage: 3), .practice(1))
        XCTAssertEqual(GrammarLessonPrimaryAction.choose(mask: 0, practiceCount: 4, hasTest: true, optionalLockedStage: 0), .practice(0))
    }

    func testActualSubunitTestIdentityRequiresExactAutoGradedCurrentTest() throws {
        let url = try PortableXCTestResources.app("grammar_course", ext: "json")
        let repo = GrammarRepository(courseURL: url)
        let topic = try XCTUnwrap(try repo.loadTopic(id: "A0-U02-T01"))
        let test = try XCTUnwrap(topic.test)
        let identity = try XCTUnwrap(GrammarMasteryTestIdentity.capture(topic))
        XCTAssertEqual(identity.topicID, Data(topic.id.utf8))
        XCTAssertEqual(identity.items, test.items)
        let wrong = GrammarTest(id: test.id, scope: test.scope, targetId: "another", passMark: test.passMark,
            instruction: test.instruction, items: test.items)
        XCTAssertNil(GrammarMasteryTestIdentity.capture(.init(index: topic.index, sections: topic.sections, practice: topic.practice, test: wrong)))
        let writing = GrammarTest(id: test.id, scope: test.scope, targetId: topic.id, passMark: test.passMark,
            instruction: test.instruction, items: [.init(id: "free", type: .freeWrite, prompt: "Write")])
        XCTAssertNil(GrammarMasteryTestIdentity.capture(.init(index: topic.index, sections: topic.sections, practice: topic.practice, test: writing)))
        let changed = GrammarTest(id: test.id, scope: test.scope, targetId: topic.id, passMark: test.passMark,
            instruction: test.instruction + " changed", items: test.items)
        XCTAssertNotEqual(GrammarMasteryTestIdentity.capture(.init(index: topic.index, sections: topic.sections, practice: topic.practice, test: changed)), identity)
        func capture(_ items: [GrammarItem], mark: Double = 0.8) -> GrammarMasteryTestIdentity? {
            let variant = GrammarTest(id: test.id, scope: test.scope, targetId: topic.id, passMark: mark,
                instruction: test.instruction, items: items)
            return GrammarMasteryTestIdentity.capture(.init(index: topic.index, sections: topic.sections, practice: topic.practice, test: variant))
        }
        XCTAssertNil(capture(test.items, mark: 0.1))
        XCTAssertNil(capture(Array(test.items.prefix(1))))
        XCTAssertNil(capture((0..<6).map { .init(id: "single-\($0)", type: .mcq, prompt: "Choose") }))
        var duplicates = test.items
        duplicates[1] = duplicates[0]
        XCTAssertNil(capture(duplicates))
    }

    func testMasterySuccessorRequiresExactDismissalAndConsumesOnlyOnce() throws {
        let url = try PortableXCTestResources.app("grammar_course", ext: "json")
        let repo = GrammarRepository(courseURL: url)
        let topic = try XCTUnwrap(try repo.loadTopic(id: "A0-U02-T01"))
        let stage = try XCTUnwrap(topic.practice.first)
        let test = try XCTUnwrap(GrammarMasteryTestIdentity.capture(topic))
        let settings = NSObject(), context = NSObject()
        let owner = WordGameLaunchOrigin(owner: .init(settingsID: ObjectIdentifier(settings),
            profileID: "fixture", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(context)),
            practiceSessionID: UUID(), mode: .tjEn)
        let origin = GrammarLessonVisitOrigin(launch: owner, repositoryID: ObjectIdentifier(repo), topicBytes: Data(topic.id.utf8))
        let presentation = UUID(), visit = UUID(), retry = UUID()
        let proof = GrammarPracticeCompletionReceipt(parentPresentationID: presentation,
            round: .init(route: .init(scope: "practice", target: stage.id, repository: ObjectIdentifier(repo)), seed: 0, id: UUID()),
            childVisit: UUID(), owner: owner, topicID: topic.id, unitID: topic.index.unitId,
            levelID: topic.index.level, stageIndex: 0)
        let request = GrammarMasterySuccessorRequest(parentVisit: visit, retryGeneration: retry, owner: origin, proof: proof, test: test)
        var gate = GrammarMasterySuccessorGate()
        XCTAssertFalse(gate.queue(request, activePresentation: nil))
        XCTAssertFalse(gate.queue(request, activePresentation: UUID()))
        XCTAssertTrue(gate.queue(request, activePresentation: presentation))
        XCTAssertFalse(gate.queue(request, activePresentation: presentation))
        XCTAssertNil(gate.consume(parentVisit: visit, retryGeneration: retry, owner: origin, test: test, ready: true))
        gate.observeDismissal(UUID())
        XCTAssertNil(gate.pending)
        XCTAssertTrue(gate.queue(request, activePresentation: presentation))
        gate.observeDismissal(presentation)
        XCTAssertNil(gate.consume(parentVisit: visit, retryGeneration: retry, owner: origin, test: test, ready: false))
        XCTAssertEqual(gate.pending, request)
        XCTAssertEqual(gate.consume(parentVisit: visit, retryGeneration: retry, owner: origin, test: test, ready: true), request)
        XCTAssertNil(gate.consume(parentVisit: visit, retryGeneration: retry, owner: origin, test: test, ready: true))
        for mismatch in ["visit", "retry", "owner", "test"] {
            XCTAssertTrue(gate.queue(request, activePresentation: presentation))
            gate.observeDismissal(presentation)
            XCTAssertNil(gate.consume(parentVisit: mismatch == "visit" ? UUID() : visit,
                retryGeneration: mismatch == "retry" ? UUID() : retry,
                owner: mismatch == "owner" ? nil : origin, test: mismatch == "test" ? nil : test, ready: true))
            XCTAssertNil(gate.pending)
        }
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

    func testFreshRouteRecoveryRequiresExactRetiredVisitAndCleanForeground() {
        struct Owner: Equatable { let id: String; let activation: UUID }
        let owner = Owner(id: "same-profile", activation: UUID())
        let replaced = Owner(id: owner.id, activation: UUID())
        var visit = GrammarLessonVisitFence<Owner>()
        visit.mount(observed: owner, foreground: true)
        func permits(_ observed: Owner?, foreground: Bool = true, visible: Bool = true,
                     clean: Bool = true, modalIdle: Bool = true) -> Bool {
            visit.permitsFreshRoute(observed: observed, foreground: foreground,
                visible: visible, cleanStorage: clean, modalIdle: modalIdle)
        }
        XCTAssertFalse(permits(owner))
        visit.revoke()
        XCTAssertTrue(permits(owner))
        XCTAssertFalse(permits(replaced))
        XCTAssertFalse(permits(nil))
        XCTAssertFalse(permits(owner, foreground: false))
        XCTAssertFalse(permits(owner, visible: false))
        XCTAssertFalse(permits(owner, clean: false))
        XCTAssertFalse(permits(owner, modalIdle: false))
        // An old visit must never be reauthorized by the recovery predicate.
        visit.mount(observed: owner, foreground: true)
        XCTAssertFalse(visit.allows(owner, observed: owner, foreground: true))
        var fresh = GrammarLessonVisitFence<Owner>()
        fresh.mount(observed: owner, foreground: true)
        XCTAssertTrue(fresh.allows(owner, observed: owner, foreground: true))
        var missing = GrammarLessonVisitFence<Owner>()
        missing.mount(observed: nil, foreground: true)
        XCTAssertFalse(missing.permitsFreshRoute(observed: owner, foreground: true,
            visible: true, cleanStorage: true, modalIdle: true))
    }

    func testRouteReplacementPreservesCurrentStepAndFencesOldRetryEvents() {
        var route = GrammarLessonRouteReplacement()
        let original = route.generation
        XCTAssertNil(route.initialStep)
        XCTAssertFalse(route.reopen(expected: UUID(), step: 3))
        XCTAssertFalse(route.reopen(expected: original, step: -1))
        XCTAssertFalse(route.reopen(expected: original, step: 4))
        XCTAssertEqual(route.generation, original)
        XCTAssertTrue(route.reopen(expected: original, step: 3))
        XCTAssertEqual(route.initialStep, 3)
        let fresh = route.generation
        XCTAssertNotEqual(fresh, original)
        XCTAssertFalse(route.reopen(expected: original, step: 1))
        XCTAssertEqual(route.initialStep, 3)
        XCTAssertEqual(route.generation, fresh)
        XCTAssertTrue(route.reopen(expected: fresh, step: 1))
        XCTAssertEqual(route.initialStep, 1)
        XCTAssertNotEqual(route.generation, fresh)
    }

    func testRenderedStepActionRejectsPreviousStepAndAwayBackGeneration() {
        let first = UUID(), next = UUID()
        let rendered = GrammarLessonStepAction(navigation: first, step: 3)
        XCTAssertTrue(rendered.matches(navigation: first, step: 3))
        XCTAssertFalse(rendered.matches(navigation: first, step: 2))
        XCTAssertFalse(rendered.matches(navigation: next, step: 3))
        let fresh = GrammarLessonStepAction(navigation: next, step: 3)
        XCTAssertTrue(fresh.matches(navigation: next, step: 3))
        XCTAssertFalse(rendered.matches(navigation: next, step: 3))
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: GrammarTopicProgressRecord.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @MainActor
    func testEarnedBadgeUsesBoundedExactTopicTestsAndPreservesLegacyData() throws {
        let container = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let topic = "fixture"
        let legacy = GrammarTopicProgressRecord(topicId: topic, unitId: "unit", levelId: "A0",
            lessonStageMask: 16, bestScorePct: 100, passed: true, testedOut: true)
        context.insert(legacy)
        try context.save()
        let progress = GrammarLessonEarnedBadge.progressDescriptor(topicID: topic)
        let best = GrammarLessonEarnedBadge.bestTestDescriptor(topicID: topic)
        let passed = GrammarLessonEarnedBadge.passedTestDescriptor(topicID: topic)
        XCTAssertEqual(progress.fetchLimit, 2)
        XCTAssertEqual(best.fetchLimit, 1)
        XCTAssertEqual(passed.fetchLimit, 1)
        func read() throws -> GrammarLessonEarnedBadge {
            try XCTUnwrap(GrammarLessonEarnedBadge.project(
                topicID: topic, unitID: "unit", levelID: "A0", context: context,
                progress: context.fetch(progress), bestTests: context.fetch(best), passedTests: context.fetch(passed)))
        }
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 0, passed: false))
        // Earlier startup reconciliation may have erased the diagnostic flag.
        // Raw passed/score without a real attempt still cannot prove mastery.
        legacy.testedOut = false
        try context.save()
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 0, passed: false))
        legacy.testedOut = true
        for attempt in [
            GrammarTestAttemptRecord(scope: "unit", targetId: topic, scorePct: 100, correctCount: 1, totalCount: 1, passed: true),
            GrammarTestAttemptRecord(scope: "topic", targetId: "other", scorePct: 100, correctCount: 1, totalCount: 1, passed: true),
            GrammarTestAttemptRecord(scope: "topic", targetId: topic, scorePct: 100, correctCount: 0, totalCount: 0, passed: true),
            GrammarTestAttemptRecord(scope: "topic", targetId: topic, scorePct: 100, correctCount: 3, totalCount: 2, passed: true),
            GrammarTestAttemptRecord(scope: "topic", targetId: topic, scorePct: 101, correctCount: 2, totalCount: 2, passed: true),
        ] { context.insert(attempt) }
        try context.save()
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 0, passed: false))
        let failed = GrammarTestAttemptRecord(scope: "topic", targetId: topic,
            scorePct: 50, correctCount: 1, totalCount: 2, passed: false)
        context.insert(failed)
        try context.save()
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 50, passed: false))
        let earned = GrammarTestAttemptRecord(scope: "topic", targetId: topic,
            scorePct: 100, correctCount: 2, totalCount: 2, passed: true)
        context.insert(earned)
        try context.save()
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 100, passed: true))
        XCTAssertEqual(try context.fetch(best).count, 1)
        XCTAssertEqual(try context.fetch(passed).count, 1)
        XCTAssertTrue(legacy.testedOut)
        XCTAssertTrue(legacy.passed)
        XCTAssertEqual(legacy.bestScorePct, 100)

        let foreign = ModelContext(container)
        let foreignRows = try foreign.fetch(passed)
        let badge = try XCTUnwrap(GrammarLessonEarnedBadge.project(topicID: topic, unitID: "unit",
            levelID: "A0", context: context, progress: [legacy], bestTests: foreignRows, passedTests: foreignRows))
        XCTAssertFalse(badge.passed)
        XCTAssertEqual(badge.bestScorePct, 0)
        XCTAssertNil(GrammarLessonEarnedBadge.project(topicID: topic, unitID: "wrong",
            levelID: "A0", context: context, progress: [legacy], bestTests: [earned], passedTests: [earned]))
        XCTAssertNil(GrammarLessonEarnedBadge.project(topicID: topic, unitID: "unit",
            levelID: "A0", context: context, progress: [legacy, legacy], bestTests: [earned], passedTests: [earned]))
    }

    func testRecordedScoreUsesExactFloorWithoutOverflow() {
        XCTAssertEqual(GrammarLessonEarnedBadge.exactRecordedScore(correct: 2, total: 3), 66)
        XCTAssertEqual(GrammarLessonEarnedBadge.exactRecordedScore(correct: 0, total: Int.max), 0)
        XCTAssertEqual(GrammarLessonEarnedBadge.exactRecordedScore(correct: Int.max, total: Int.max), 100)
        XCTAssertEqual(GrammarLessonEarnedBadge.exactRecordedScore(correct: Int.max - 1, total: Int.max), 99)
        XCTAssertNil(GrammarLessonEarnedBadge.exactRecordedScore(correct: -1, total: 3))
        XCTAssertNil(GrammarLessonEarnedBadge.exactRecordedScore(correct: 4, total: 3))
        XCTAssertNil(GrammarLessonEarnedBadge.exactRecordedScore(correct: 0, total: 0))
    }

    @MainActor
    func testInconsistentTopScoreNeverCertifiesMasteryAndSeparateGenuinePassStillDoes() throws {
        let container = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let topic = "fixture"
        let legacy = GrammarTopicProgressRecord(topicId: topic, unitId: "unit", levelId: "A0",
            lessonStageMask: 16, bestScorePct: 100, passed: true, testedOut: true)
        context.insert(legacy)
        let genuine = GrammarTestAttemptRecord(scope: "topic", targetId: topic,
            scorePct: 90, correctCount: 9, totalCount: 10, passed: true)
        let malformedBest = GrammarTestAttemptRecord(scope: "topic", targetId: topic,
            scorePct: 100, correctCount: 1, totalCount: 2, passed: false)
        context.insert(genuine)
        context.insert(malformedBest)
        try context.save()
        let progress = GrammarLessonEarnedBadge.progressDescriptor(topicID: topic)
        let best = GrammarLessonEarnedBadge.bestTestDescriptor(topicID: topic)
        let passed = GrammarLessonEarnedBadge.passedTestDescriptor(topicID: topic)
        func read() throws -> GrammarLessonEarnedBadge {
            try XCTUnwrap(GrammarLessonEarnedBadge.project(
                topicID: topic, unitID: "unit", levelID: "A0", context: context,
                progress: context.fetch(progress), bestTests: context.fetch(best), passedTests: context.fetch(passed)))
        }
        // Highest score is malformed; a separately selected, genuine pass still
        // provides its own recorded score without inspecting unbounded history.
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 90, passed: true))
        let malformedPass = GrammarTestAttemptRecord(scope: "topic", targetId: topic,
            scorePct: 99, correctCount: 1, totalCount: 2, passed: true)
        context.insert(malformedPass)
        try context.save()
        // Now both bounded candidates are inconsistent. Do not invent a score
        // or claim a retake; the stored older genuine pass remains unchanged.
        XCTAssertEqual(try read(), .init(lessonStageMask: 16, bestScorePct: 0, passed: false))
        XCTAssertTrue(genuine.passed)
        XCTAssertEqual(genuine.scorePct, 90)
        XCTAssertTrue(legacy.testedOut)
        XCTAssertEqual(legacy.bestScorePct, 100)
        XCTAssertEqual(malformedPass.scorePct, 99)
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
