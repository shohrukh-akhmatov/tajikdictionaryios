import Foundation
import SwiftData
import Combine
import SwiftUI
import UIKit

/// Lesson viewing and existing practice completion only, never mastery.
enum GrammarLessonPrimaryAction: Equatable {
    case practice(Int)
    case mastery
    case none

    static func choose(mask: Int, practiceCount: Int, hasTest: Bool, optionalLockedStage: Int? = nil) -> Self {
        // The existing writer uses four practice-stage bits.
        guard mask >= 0, (0...4).contains(practiceCount) else { return .none }
        if let index = (0..<practiceCount).first(where: {
            (mask & (1 << (4 + $0))) == 0 && !(optionalLockedStage == 3 && $0 == 3)
        }) {
            return .practice(index)
        }
        return hasTest ? .mastery : .none
    }

    static func viewedStageMask(current: Int, step: Int) -> Int? {
        guard current >= 0, (0..<4).contains(step) else { return nil }
        return current | (1 << step)
    }
}

struct GrammarLessonVisitOrigin: Equatable {
    let launch: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let topicBytes: Data
}

/// An exact current, free, all-auto-graded topic test. The identity pins the
/// complete authored question set, not only the topic's displayed title.
struct GrammarMasteryTestIdentity: Equatable {
    let topicID: Data
    let unitID: Data
    let levelID: Data
    let testID: Data
    let passMark: Double
    let instruction: Data
    let prose: Data
    let items: [GrammarItem]

    static func capture(_ detail: GrammarTopicDetail) -> Self? {
        guard let test = detail.test, test.scope == "topic", !test.id.isEmpty,
              test.targetId.utf8.elementsEqual(detail.index.id.utf8), test.passMark == 0.8,
              test.items.count >= 6, Set(test.items.map(\.type)).count >= 3,
              test.items.allSatisfy({ $0.type.isAutoGraded && !$0.id.isEmpty }),
              Set(test.items.map { Data($0.id.utf8) }).count == test.items.count else { return nil }
        return .init(topicID: Data(detail.index.id.utf8), unitID: Data(detail.index.unitId.utf8),
                     levelID: Data(detail.index.level.utf8), testID: Data(test.id.utf8), passMark: test.passMark,
                     instruction: Data(test.instruction.utf8), prose: Data(test.proseMd.utf8), items: test.items)
    }
}

struct GrammarMasterySuccessorRequest: Equatable {
    let parentVisit: UUID
    let retryGeneration: UUID
    let owner: GrammarLessonVisitOrigin
    let proof: GrammarPracticeCompletionReceipt
    let test: GrammarMasteryTestIdentity
}

/// The old practice cover must actually dismiss before the parent may mint a
/// new test cover. One queue/one consume; no implicit pass or score.
struct GrammarMasterySuccessorGate {
    private(set) var pending: GrammarMasterySuccessorRequest?
    private(set) var dismissed = false

    mutating func queue(_ request: GrammarMasterySuccessorRequest, activePresentation: UUID?) -> Bool {
        guard pending == nil, request.proof.parentPresentationID == activePresentation else { return false }
        pending = request
        dismissed = false
        return true
    }

    mutating func observeDismissal(_ presentation: UUID?) {
        guard let pending, pending.proof.parentPresentationID == presentation else { cancel(); return }
        dismissed = true
    }

    mutating func consume(parentVisit: UUID, retryGeneration: UUID, owner: GrammarLessonVisitOrigin?,
                          test: GrammarMasteryTestIdentity?, ready: Bool) -> GrammarMasterySuccessorRequest? {
        guard ready, dismissed, let request = pending else { return nil }
        cancel()
        guard request.parentVisit == parentVisit, request.retryGeneration == retryGeneration,
              request.owner == owner, request.test == test else { return nil }
        return request
    }

    mutating func cancel() { pending = nil; dismissed = false }
}

struct GrammarLessonVisitFence<Owner: Equatable> {
    private(set) var hasStarted = false
    private(set) var owner: Owner? = nil
    private(set) var revoked = false

    mutating func mount(observed: Owner?, foreground: Bool) {
        guard !hasStarted else {
            if observed != owner || !foreground { revoke() }
            return
        }
        hasStarted = true
        if foreground { owner = observed }
        if owner == nil { revoked = true }
    }

    mutating func revoke() { revoked = true }

    func allows(_ expected: Owner?, observed: Owner?, foreground: Bool) -> Bool {
        hasStarted && !revoked && foreground && owner != nil && expected == owner && observed == owner
    }

    // A retired visit itself can never become current. Only a direct user
    // action may ask the parent to replace it with an independently mounted
    // route, while the original exact owner and clean local state still exist.
    func permitsFreshRoute(observed: Owner?, foreground: Bool, visible: Bool,
                           cleanStorage: Bool, modalIdle: Bool) -> Bool {
        hasStarted && revoked && foreground && visible && cleanStorage && modalIdle &&
            owner != nil && observed == owner
    }
}

struct GrammarLessonStepAction: Equatable {
    let navigation: UUID
    let step: Int

    func matches(navigation currentNavigation: UUID, step currentStep: Int) -> Bool {
        navigation == currentNavigation && step == currentStep
    }
}

struct GrammarLessonRouteReplacement {
    private(set) var generation = UUID()
    private(set) var initialStep: Int? = nil

    mutating func reopen(expected: UUID, step: Int) -> Bool {
        guard expected == generation, (0..<4).contains(step) else { return false }
        generation = UUID()
        initialStep = step
        return true
    }
}

/// One grammar-stage exposure transaction on the already mounted context.
/// A false result is unconfirmed; it must not be presented as saved or retried
/// blindly. The caller must provide a current route/owner predicate.
enum GrammarLessonStageWriter {
    @MainActor
    static func record(
        context: ModelContext, topicID: String, unitID: String, levelID: String, step: Int,
        stillCurrent: () -> Bool, save: (ModelContext) throws -> Void = { try $0.save() }
    ) -> Bool {
        guard stillCurrent(), !context.hasChanges else { return false }
        let tid = topicID
        let descriptor = FetchDescriptor<GrammarTopicProgressRecord>(predicate: #Predicate { $0.topicId == tid })
        var mutated = false
        var didSave = false
        do {
            let rows = try context.fetch(descriptor)
            guard rows.count <= 1 else { return false }
            let existing = rows.first
            if let existing, (!existing.topicId.utf8.elementsEqual(topicID.utf8) ||
                !existing.unitId.utf8.elementsEqual(unitID.utf8) ||
                !existing.levelId.utf8.elementsEqual(levelID.utf8)) { return false }
            let oldMask = existing?.lessonStageMask ?? 0
            guard let nextMask = GrammarLessonPrimaryAction.viewedStageMask(current: oldMask, step: step),
                  stillCurrent(), !context.hasChanges else { return false }
            if nextMask == oldMask { return true }
            let record = existing ?? GrammarTopicProgressRecord(topicId: topicID, unitId: unitID, levelId: levelID)
            mutated = true
            record.lessonStageMask = nextMask
            record.updatedAt = .now
            if existing == nil { context.insert(record) }
            guard stillCurrent() else { context.rollback(); return false }
            try save(context)
            didSave = true
            guard !context.hasChanges else { context.rollback(); return false }
            let readback = try context.fetch(descriptor)
            guard stillCurrent(), !context.hasChanges, readback.count == 1,
                  let confirmed = readback.first else { return false }
            return confirmed.topicId.utf8.elementsEqual(topicID.utf8) &&
                confirmed.unitId.utf8.elementsEqual(unitID.utf8) &&
                confirmed.levelId.utf8.elementsEqual(levelID.utf8) &&
                confirmed.lessonStageMask == nextMask
        } catch {
            // No await occurs after a clean-context admission. Roll back only
            // the still-pending changes of this synchronous operation.
            if mutated && !didSave { context.rollback() }
            return false
        }
    }
}

/// Read-only recorded test evidence; no diagnostic flag, raw score or due date constitutes a test.
enum GrammarRecordedEvidence {
    enum Scope: String, Hashable { case topic, level }
    struct Target: Hashable {
        let scope: Scope
        let bytes: Data
        init(_ scope: Scope, _ id: String) { self.scope = scope; self.bytes = Data(id.utf8) }
        var id: String { String(decoding: bytes, as: UTF8.self) }
    }
    struct Summary: Equatable {
        let bestScorePct: Int
        let passed: Bool
        let hasRecordedAttempt: Bool
    }
    typealias Map = [Target: Summary]
    // Current bundled curriculum has 233 topics; no unbounded target reads.
    static let maximumTargets = 1024

    private static func descriptor(_ target: Target, passedOnly: Bool) -> FetchDescriptor<GrammarTestAttemptRecord> {
        let id = target.id, scope = target.scope.rawValue
        var d: FetchDescriptor<GrammarTestAttemptRecord>
        if passedOnly {
            d = FetchDescriptor(predicate: #Predicate<GrammarTestAttemptRecord> { row in
                row.targetId == id && row.scope == scope && row.passed && row.totalCount > 0 &&
                row.correctCount > 0 && row.correctCount <= row.totalCount && row.scorePct >= 0 && row.scorePct <= 100
            })
        } else {
            d = FetchDescriptor(predicate: #Predicate<GrammarTestAttemptRecord> { row in
                row.targetId == id && row.scope == scope && row.totalCount > 0 && row.correctCount >= 0 &&
                row.correctCount <= row.totalCount && row.scorePct >= 0 && row.scorePct <= 100
            })
        }
        d.sortBy = [SortDescriptor(\GrammarTestAttemptRecord.scorePct, order: .reverse),
                    SortDescriptor(\GrammarTestAttemptRecord.id)]
        d.fetchLimit = 1
        return d
    }

    @MainActor
    private static func candidate(_ target: Target, passedOnly: Bool, in context: ModelContext) throws
        -> GrammarTestAttemptRecord? {
        let rows = try context.fetch(descriptor(target, passedOnly: passedOnly))
        guard rows.count == 1, let row = rows.first,
              TodayQueryRowsAdmission.allCurrent(rows, context: context), !row.id.isEmpty,
              row.targetId.utf8.elementsEqual(target.bytes),
              row.scope.utf8.elementsEqual(target.scope.rawValue.utf8),
              GrammarLessonEarnedBadge.exactRecordedScore(correct: row.correctCount, total: row.totalCount) == row.scorePct,
              !passedOnly || (row.passed && row.correctCount > 0) else { return nil }
        return row
    }

    /// Also used in an already fenced completion transaction; no writes here.
    @MainActor
    static func hasPass(_ target: Target, in context: ModelContext) throws -> Bool {
        try candidate(target, passedOnly: true, in: context) != nil
    }

    @MainActor
    static func read(_ target: Target, in context: ModelContext, includeBest: Bool = true) throws -> Summary {
        let pass = try candidate(target, passedOnly: true, in: context)
        let best: GrammarTestAttemptRecord?
        if includeBest && target.scope == .topic {
            best = try candidate(target, passedOnly: false, in: context)
        } else { best = nil }
        return .init(bestScorePct: max(pass?.scorePct ?? 0, best?.scorePct ?? 0), passed: pass != nil,
                     hasRecordedAttempt: pass != nil || best != nil)
    }

    /// The writer must distinguish a physically empty query from malformed
    /// prior evidence. A filtered read projection is deliberately not sufficient
    /// authority to replace an existing FSRS schedule.
    enum WriterFailure: Error { case ambiguousPriorAttempt }

    @MainActor
    private static func writerCandidate(_ target: Target, passedOnly: Bool, in context: ModelContext) throws
        -> GrammarTestAttemptRecord? {
        let id = target.id, scope = target.scope.rawValue
        var d: FetchDescriptor<GrammarTestAttemptRecord>
        if passedOnly {
            d = FetchDescriptor(predicate: #Predicate<GrammarTestAttemptRecord> { row in
                row.targetId == id && row.scope == scope && row.passed
            })
        } else {
            d = FetchDescriptor(predicate: #Predicate<GrammarTestAttemptRecord> { row in
                row.targetId == id && row.scope == scope
            })
        }
        // No validity filter: even corrupt counts or an out-of-range score
        // must not become indistinguishable from a genuinely absent attempt.
        d.sortBy = [SortDescriptor(\GrammarTestAttemptRecord.scorePct, order: .reverse),
                    SortDescriptor(\GrammarTestAttemptRecord.id)]
        d.fetchLimit = 1
        let rows = try context.fetch(d)
        if rows.isEmpty { return nil }
        guard rows.count == 1, let row = rows.first,
              TodayQueryRowsAdmission.allCurrent(rows, context: context), !row.id.isEmpty,
              row.targetId.utf8.elementsEqual(target.bytes),
              row.scope.utf8.elementsEqual(target.scope.rawValue.utf8),
              GrammarLessonEarnedBadge.exactRecordedScore(correct: row.correctCount, total: row.totalCount) == row.scorePct,
              !row.passed || row.correctCount > 0,
              !passedOnly || row.passed else { throw WriterFailure.ambiguousPriorAttempt }
        return row
    }

    /// At most two bounded raw candidate reads. If either is ambiguous,
    /// abort before any test/XP/progress write; do not treat it as first study.
    @MainActor
    static func readForTopicRetest(_ target: Target, in context: ModelContext) throws -> Summary {
        guard target.scope == .topic else { throw WriterFailure.ambiguousPriorAttempt }
        let best = try writerCandidate(target, passedOnly: false, in: context)
        let pass = try writerCandidate(target, passedOnly: true, in: context)
        return .init(bestScorePct: max(best?.scorePct ?? 0, pass?.scorePct ?? 0), passed: pass != nil,
                     hasRecordedAttempt: best != nil || pass != nil)
    }

    static func courseTargets(_ course: GrammarCourseIndex) -> [GrammarRoadmapActionPolicy.TopicIdentity]? {
        guard GrammarRoadmapIndexPolicy.isUsable(course) else { return nil }
        let targets = course.units.flatMap { unit in
            unit.topics.compactMap { topic -> GrammarRoadmapActionPolicy.TopicIdentity? in
                guard topic.unitId.utf8.elementsEqual(unit.id.utf8),
                      topic.level.utf8.elementsEqual(unit.level.utf8) else { return nil }
                return .init(topicID: topic.id, unitID: unit.id, levelID: unit.level)
            }
        }
        guard targets.count == course.units.reduce(0, { $0 + $1.topics.count }), targets.count <= maximumTargets,
              course.levels.count <= maximumTargets - targets.count else { return nil }
        return targets
    }

    @MainActor
    static func identity(_ row: GrammarTopicProgressRecord) -> GrammarRoadmapActionPolicy.TopicIdentity {
        .init(topicID: row.topicId, unitID: row.unitId, levelID: row.levelId)
    }

    /// Only unique exact curriculum/store identities. No first-wins duplicates.
    @MainActor
    static func scopedRows(_ rows: [GrammarTopicProgressRecord],
                           available: [GrammarRoadmapActionPolicy.TopicIdentity]) -> [GrammarTopicProgressRecord] {
        let byID = Dictionary(grouping: rows, by: \.topicId)
        return available.compactMap { target in
            guard let matches = byID[target.topicID], matches.count == 1, let row = matches.first,
                  identity(row) == target else { return nil }
            return row
        }
    }

    static func shouldScheduleAfterTest(priorEarned: Bool, passed: Bool) -> Bool {
        priorEarned || passed
    }

    @MainActor
    static func isDue(_ row: GrammarTopicProgressRecord, now: Date, earnedPass: Bool) -> Bool {
        guard earnedPass, let due = row.nextReviewAt, due.timeIntervalSinceReferenceDate.isFinite else { return false }
        return due <= now
    }

    @MainActor
    static func sortedDue(_ rows: [GrammarTopicProgressRecord], now: Date, evidence: Map) -> [GrammarTopicProgressRecord] {
        rows.filter { isDue($0, now: now, earnedPass: evidence[Target(.topic, $0.topicId)]?.passed == true) }
            .sorted { lhs, rhs in
                let a = lhs.nextReviewAt ?? .distantFuture, b = rhs.nextReviewAt ?? .distantFuture
                if a != b { return a < b }
                return lhs.topicId.utf8.lexicographicallyPrecedes(rhs.topicId.utf8)
            }
    }

    /// Targeted progress reads only, at most two matches per exact curriculum identity.
    @MainActor
    static func readRows(in context: ModelContext,
                         targets: [GrammarRoadmapActionPolicy.TopicIdentity]) throws -> [GrammarTopicProgressRecord] {
        guard targets.count <= maximumTargets else { throw CocoaError(.fileReadUnknown) }
        var rows: [GrammarTopicProgressRecord] = []
        for target in targets {
            let matches = try context.fetch(GrammarLessonEarnedBadge.progressDescriptor(topicID: target.topicID))
            guard TodayQueryRowsAdmission.allCurrent(matches, context: context) else { throw CocoaError(.fileReadUnknown) }
            if matches.count == 1, let row = matches.first, identity(row) == target { rows.append(row) }
        }
        return rows
    }
}

/// Bounded read-only badge projection. An old diagnostic flag (or a flag
/// already cleared by a historical startup reconciliation) is not a test.
/// Never rewrite the raw lesson record or its scheduling fields here.
struct GrammarLessonEarnedBadge: Equatable {
    let lessonStageMask: Int
    let bestScorePct: Int
    let passed: Bool

    static func progressDescriptor(topicID: String) -> FetchDescriptor<GrammarTopicProgressRecord> {
        var d = FetchDescriptor<GrammarTopicProgressRecord>(
            predicate: #Predicate { $0.topicId == topicID })
        d.fetchLimit = 2 // detect an ambiguous matching row, never hydrate the whole course
        return d
    }

    static func bestTestDescriptor(topicID: String) -> FetchDescriptor<GrammarTestAttemptRecord> {
        var d = FetchDescriptor<GrammarTestAttemptRecord>(
            predicate: #Predicate { row in
                row.targetId == topicID && row.scope == "topic" && row.totalCount > 0 &&
                    row.correctCount >= 0 && row.correctCount <= row.totalCount &&
                    row.scorePct >= 0 && row.scorePct <= 100
            },
            sortBy: [SortDescriptor(\GrammarTestAttemptRecord.scorePct, order: .reverse),
                     SortDescriptor(\GrammarTestAttemptRecord.id)])
        d.fetchLimit = 1
        return d
    }

    static func passedTestDescriptor(topicID: String) -> FetchDescriptor<GrammarTestAttemptRecord> {
        var d = FetchDescriptor<GrammarTestAttemptRecord>(
            predicate: #Predicate { row in
                row.targetId == topicID && row.scope == "topic" && row.passed &&
                    row.totalCount > 0 && row.correctCount > 0 &&
                    row.correctCount <= row.totalCount && row.scorePct >= 0 && row.scorePct <= 100
            },
            sortBy: [SortDescriptor(\GrammarTestAttemptRecord.scorePct, order: .reverse),
                     SortDescriptor(\GrammarTestAttemptRecord.id)])
        d.fetchLimit = 1
        return d
    }

    /// The actual writer uses floor(correct * 100 / total). Full-width
    /// arithmetic validates that exact integer ratio without overflow, even
    /// for damaged historical counts near Int.max.
    static func exactRecordedScore(correct: Int, total: Int) -> Int? {
        guard total > 0, correct >= 0, correct <= total else { return nil }
        let product = UInt(correct).multipliedFullWidth(by: 100)
        let quotient = UInt(total).dividingFullWidth(product).quotient
        return Int(quotient) // 0...100 by the validated count bounds
    }

    @MainActor
    static func project(topicID: String, unitID: String, levelID: String, context: ModelContext,
                        progress: [GrammarTopicProgressRecord], bestTests: [GrammarTestAttemptRecord],
                        passedTests: [GrammarTestAttemptRecord]) -> Self? {
        guard !context.hasChanges, progress.count == 1,
              TodayQueryRowsAdmission.allCurrent(progress, context: context),
              let row = progress.first, row.topicId.utf8.elementsEqual(topicID.utf8),
              row.unitId.utf8.elementsEqual(unitID.utf8), row.levelId.utf8.elementsEqual(levelID.utf8),
              row.lessonStageMask >= 0 else { return nil }

        func valid(_ rows: [GrammarTestAttemptRecord], requiresPass: Bool) -> GrammarTestAttemptRecord? {
            guard rows.count == 1, TodayQueryRowsAdmission.allCurrent(rows, context: context),
                  let test = rows.first, !test.id.isEmpty, test.scope.utf8.elementsEqual("topic".utf8),
                  test.targetId.utf8.elementsEqual(topicID.utf8), test.totalCount > 0,
                  (0...test.totalCount).contains(test.correctCount), (0...100).contains(test.scorePct),
                  exactRecordedScore(correct: test.correctCount, total: test.totalCount) == test.scorePct,
                  !requiresPass || (test.passed && test.correctCount > 0) else { return nil }
            return test
        }
        // Stored attempts do not carry the authored test version or pass mark.
        // Report only their actual sane recorded score/pass, not a new claim
        // about the current test question set. Preserve all raw legacy fields.
        let best = valid(bestTests, requiresPass: false)
        let passed = valid(passedTests, requiresPass: true)
        // If the highest-scoring row is inconsistent, do not look past
        // the bounded query or invent its score. A separately verified pass
        // can still provide its own genuine recorded score.
        return .init(lessonStageMask: row.lessonStageMask,
                     bestScorePct: max(best?.scorePct ?? 0, passed?.scorePct ?? 0),
                     passed: passed != nil)
    }
}

struct GrammarTopicLessonView: View {
    let topicId: String
    let repository: GrammarRepository
    var initialStep: Int = 0
    @State private var replacement = GrammarLessonRouteReplacement()

    var body: some View {
        let generation = replacement.generation
        GrammarTopicLessonRoute(
            topicId: topicId, repository: repository,
            initialStep: replacement.initialStep ?? initialStep
        ) { step in
            // A late callback from a replaced child cannot replace its successor.
            _ = replacement.reopen(expected: generation, step: step)
        }
        .id(generation)
    }
}

private struct GrammarTopicLessonRoute: View {
    let topicId: String
    let repository: GrammarRepository
    let initialStep: Int
    let onReopen: (Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.dictionaryRepository) private var dictionaryRepository
    @Environment(\.scenePhase) private var scenePhase
    @Query private var progressRecords: [GrammarTopicProgressRecord]
    @Query private var bestTopicTests: [GrammarTestAttemptRecord]
    @Query private var passedTopicTests: [GrammarTestAttemptRecord]

    init(topicId: String, repository: GrammarRepository, initialStep: Int,
         onReopen: @escaping (Int) -> Void) {
        self.topicId = topicId
        self.repository = repository
        self.initialStep = initialStep
        self.onReopen = onReopen
        _progressRecords = Query(GrammarLessonEarnedBadge.progressDescriptor(topicID: topicId), transaction: nil)
        _bestTopicTests = Query(GrammarLessonEarnedBadge.bestTestDescriptor(topicID: topicId), transaction: nil)
        _passedTopicTests = Query(GrammarLessonEarnedBadge.passedTestDescriptor(topicID: topicId), transaction: nil)
    }

    private typealias LessonLoad = GrammarLessonLoad<GrammarTopicDetail>
    @State private var lessonLoad = LessonLoad()
    @State private var retryGeneration = UUID()
    @State private var stepIndex = 0
    @State private var stepNavigation = UUID()
    @State private var visit = GrammarLessonVisitFence<GrammarLessonVisitOrigin>()
    @State private var stageWriteUnconfirmed = false
    @State private var activeLookup: GrammarInlineLookupAdmission?
    @State private var activeSession: LessonSessionPresentation?
    @State private var presentedSessionID: UUID?
    @State private var parentVisit = UUID()
    @State private var lessonVisible = false
    @State private var masterySuccessor = GrammarMasterySuccessorGate()

    private struct LessonSessionPresentation: Identifiable {
        let id = UUID()
        let owner: GrammarLessonVisitOrigin
        let launch: GrammarSessionLaunch
        let parentVisit: UUID
        let retryGeneration: UUID
        var practiceStageIndex: Int? = nil
        var masteryTest: GrammarMasteryTestIdentity? = nil
    }

    private struct LoadScope: Equatable {
        let topicID: String
        let retryGeneration: UUID
        let mount: LessonLoad.Mount?
        let owner: GrammarLessonVisitOrigin?
    }

    private var foreground: Bool {
        scenePhase == .active && UIApplication.shared.applicationState == .active
    }

    private var observedOwner: GrammarLessonVisitOrigin? {
        guard let mountedOrigin,
              let launch = WordGameLaunchOrigin.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              launch.mode.supportsEnglishPractice,
              settings.admitsMountedProfileAuthority(launch.owner),
              mountedOrigin.profileID.utf8.elementsEqual(launch.owner.profileID.utf8)
        else { return nil }
        return .init(launch: launch, repositoryID: ObjectIdentifier(repository), topicBytes: Data(topicId.utf8))
    }

    private var ownerCurrent: Bool {
        visit.allows(visit.owner, observed: observedOwner, foreground: foreground)
    }

    private var detail: GrammarTopicDetail? {
        guard case .loaded(let detail) = lessonLoad.outcome(for: topicId) else { return nil }
        return detail
    }

    private var steps: [String] {
        [
            AppLanguage.localized("1. Discover"),
            AppLanguage.localized("2. Meaning"),
            AppLanguage.localized("3. Form"),
            AppLanguage.localized("4. Notes & Practice"),
        ]
    }

    private var matchingProgress: [GrammarTopicProgressRecord] {
        progressRecords.filter { $0.topicId.utf8.elementsEqual(topicId.utf8) }
    }

    private var canPresentProgress: Bool {
        guard ownerCurrent, !stageWriteUnconfirmed, let detail, (0...4).contains(detail.practice.count) else { return false }
        let rows = matchingProgress
        guard rows.count <= 1, rows.count == progressRecords.count,
              TodayQueryRowsAdmission.allCurrent(rows, context: modelContext) else { return false }
        guard let row = rows.first else { return true }
        return row.unitId.utf8.elementsEqual(detail.index.unitId.utf8) &&
            row.levelId.utf8.elementsEqual(detail.index.level.utf8) && row.lessonStageMask >= 0
    }

    private var topicProgress: GrammarLessonEarnedBadge? {
        guard canPresentProgress, ownerCurrent, lessonVisible, let detail else { return nil }
        return GrammarLessonEarnedBadge.project(topicID: topicId, unitID: detail.index.unitId,
            levelID: detail.index.level, context: modelContext, progress: matchingProgress,
            bestTests: bestTopicTests, passedTests: passedTopicTests)
    }

    var body: some View {
        if settings.studyMode.supportsEnglishPractice {
            englishLesson
        } else {
            ContentUnavailableView("English grammar only", systemImage: "text.book.closed",
                                   description: Text("Russian grammar lessons are not available yet."))
        }
    }

    private var englishLesson: some View {
        let scope = LoadScope(topicID: topicId, retryGeneration: retryGeneration, mount: lessonLoad.mount, owner: visit.owner)
        let renderedStep = GrammarLessonStepAction(navigation: stepNavigation, step: stepIndex)
        return ScrollView {
            if visit.revoked {
                retiredVisitPanel
            } else if let detail {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(steps.enumerated()), id: \.offset) { idx, title in
                                Button {
                                    selectStep(idx, rendered: renderedStep, scope: scope)
                                } label: {
                                    Text(title)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(stepIndex == idx ? AppTheme.accent : AppTheme.card, in: Capsule())
                                        .foregroundStyle(stepIndex == idx ? .white : AppTheme.textPrimary)
                                }
                                .buttonStyle(.adaptivePlain)
                            }
                        }
                    }

                    if !detail.index.canDo.isEmpty || !detail.index.objectives.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.35)) {
                            VStack(alignment: .leading, spacing: 6) {
                                if !detail.index.canDo.isEmpty {
                                    Text(AppLanguage.localized("Can-Do Goal")).font(.caption.weight(.bold))
                                    Text(detail.index.canDo).font(.subheadline)
                                }
                                if !detail.index.objectives.isEmpty {
                                    Text(AppLanguage.localized("Learning Objectives (Meaning · Form · Use)"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.accent)
                                    ForEach(detail.index.objectives, id: \.self) { obj in
                                        Text("• \(obj)").font(.caption)
                                    }
                                }
                            }
                            .padding(14)
                        }
                    }

                    if !detail.index.prerequisites.isEmpty || !detail.index.recycles.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            if !detail.index.prerequisites.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text(AppLanguage.localized("Prerequisites:"))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                        ForEach(detail.index.prerequisites, id: \.self) { preId in
                                            NavigationLink {
                                                GrammarTopicLessonView(topicId: preId, repository: repository)
                                            } label: {
                                                Text(preId)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(AppTheme.card, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            if !detail.index.recycles.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text(AppLanguage.localized("Recycles:"))
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                        ForEach(detail.index.recycles, id: \.self) { recId in
                                            NavigationLink {
                                                GrammarTopicLessonView(topicId: recId, repository: repository)
                                            } label: {
                                                Text(recId)
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(AppTheme.card, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    switch stepIndex {
                    case 0:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Guided Discovery")).font(.headline)
                                if lookupHandler(scope) != nil {
                                    Text(AppLanguage.localized("Tip: Tap a word below for an instant dictionary lookup."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.accent)
                                }
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Discover"] ?? "",
                                    onWordTap: lookupHandler(scope)
                                )
                            }
                            .padding(14)
                        }
                    case 1:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Meaning & Use")).font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Meaning and Use"] ?? "",
                                    onWordTap: lookupHandler(scope)
                                )
                            }
                            .padding(14)
                        }
                    case 2:
                        AppCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(AppLanguage.localized("Form")).font(.headline)
                                GrammarMarkdownSectionView(
                                    markdown: detail.sections["Form"] ?? "",
                                    onWordTap: lookupHandler(scope)
                                )
                            }
                            .padding(14)
                        }
                        if let sound = detail.sections["Spelling and Sound"], !sound.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Spelling & Sound")).font(.headline)
                                    IpaChipRowView(markdown: sound)
                                    GrammarMarkdownSectionView(markdown: sound)
                                }
                                .padding(14)
                            }
                        }
                    default:
                        if let notes = detail.sections["Learner Language Notes"], !notes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Learner Notes (L1 Contrastive)")).font(.headline)
                                    GrammarMarkdownSectionView(
                                        markdown: notes,
                                        appLanguageCode: settings.appLanguage.rawValue,
                                        prioritizeL1Notes: true
                                    )
                                }
                                .padding(14)
                            }
                        }
                        if let mistakes = detail.sections["Common Mistakes"], !mistakes.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Common Mistakes")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: mistakes)
                                }
                                .padding(14)
                            }
                        }
                        if let examples = detail.sections["Examples"], !examples.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Examples")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: examples, onWordTap: lookupHandler(scope))
                                }
                                .padding(14)
                            }
                        }
                        if let kp = detail.sections["Key Points"], !kp.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Key Points")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: kp)
                                }
                                .padding(14)
                            }
                        }
                        if let rem = detail.sections["Remediation and Review"], !rem.isEmpty {
                            AppCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(AppLanguage.localized("Remediation & Study Guide")).font(.headline)
                                    GrammarMarkdownSectionView(markdown: rem)
                                }
                                .padding(14)
                            }
                        }
                    }

                    if canPresentProgress {
                        practiceAndMasteryCard(detail: detail, scope: scope)
                    } else {
                        Text(stageWriteUnconfirmed
                             ? AppLanguage.localized("Could not save this practice")
                             : AppLanguage.localized("Saved data unavailable"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }

                    HStack {
                        if stepIndex > 0 {
                            Button(AppLanguage.localized("Previous")) { selectStep(renderedStep.step - 1, rendered: renderedStep, scope: scope) }
                                .buttonStyle(.adaptiveBordered)
                        }
                        Spacer()
                        if stepIndex < steps.count - 1 {
                            Button(AppLanguage.localized("Next Step")) { selectStep(renderedStep.step + 1, rendered: renderedStep, scope: scope) }
                                .buttonStyle(.adaptiveBorderedProminent)
                        } else if canPresentProgress {
                            switch GrammarLessonPrimaryAction.choose(
                                mask: topicProgress?.lessonStageMask ?? 0,
                                practiceCount: detail.practice.count, hasTest: GrammarMasteryTestIdentity.capture(detail) != nil,
                                optionalLockedStage: !settings.plusActive && detail.practice.indices.contains(3) &&
                                    detail.practice[3].items.contains(where: { $0.type == .freeWrite }) ? 3 : nil
                            ) {
                            case .practice(let index):
                                if detail.practice.indices.contains(index) {
                                    Button(AppLanguage.localized("Continue Practice")) {
                                        launchSession(scopeType: "practice", targetId: detail.practice[index].id, scope: scope)
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                    .disabled(!canAct(scope))
                                }
                            case .mastery:
                                // The final-step action is pinned below the scroll view.
                                EmptyView()
                            case .none:
                                EmptyView()
                            }
                        }
                    }
                    // The four learning stages are one lesson. Place the
                    // optional banner at the end of the final notes, never
                    // inside practice, mastery testing or lookup sheets.
                    if stepIndex == steps.count - 1 {
                        InlineBannerAd(placement: .grammarLessonEnd, admitted: {
                            stepIndex == steps.count - 1 && detail.index.id == topicId &&
                                canAct(scope)
                        })
                    }
                }
                .padding(16)
            } else if let failedRequest = lessonLoad.failedRequest(for: scope.topicID, mount: scope.mount) {
                VStack(spacing: 12) {
                    Label(AppLanguage.localized("Lesson unavailable"), systemImage: "text.book.closed")
                        .font(.headline)
                    Button(AppLanguage.localized("Retry lesson")) {
                        retryLesson(failedRequest, scope: scope)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    Button(AppLanguage.localized("Back")) {
                        backFromUnavailable(failedRequest, scope: scope)
                    }
                        .buttonStyle(.adaptiveBordered)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ProgressView(AppLanguage.localized("Loading lesson…"))
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // A topic test is free and independent of optional practice. Keep its
            // action visible throughout the final notes, not buried in lesson rows.
            if !visit.revoked, stepIndex == steps.count - 1, let detail,
               GrammarMasteryTestIdentity.capture(detail) != nil {
                VStack(spacing: 6) {
                    Button {
                        launchSession(scopeType: "topic_test", targetId: detail.index.id, scope: scope)
                    } label: {
                        Label(topicProgress?.passed == true
                              ? AppLanguage.localized("Retake Mastery Test")
                              : AppLanguage.localized("Take Mastery Test"), systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .disabled(!canPresentProgress || !canAct(scope))
                    if !canPresentProgress {
                        Text(AppLanguage.localized("Saved data unavailable"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(AppTheme.background)
            }
        }
        .background(AppTheme.background)
        .navigationTitle(detail?.index.title ?? topicId)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            lessonVisible = true
            let firstMount = !visit.hasStarted
            visit.mount(observed: observedOwner, foreground: foreground)
            if firstMount { stepIndex = max(0, min(3, initialStep)) }
            lessonLoad.activate()
            advanceMasterySuccessorIfReady()
        }
        .onDisappear {
            lessonVisible = false
            lessonLoad.revoke(scope.mount)
            if presentedSessionID == nil && activeLookup == nil { masterySuccessor.cancel() }
        }
        .onChange(of: observedOwner) { _, current in
            guard visit.hasStarted, current != visit.owner else { return }
            retireActions()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { retireActions() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            retireActions()
        }
        .task(id: scope) {
            guard !Task.isCancelled, isCurrentLessonScope(scope),
                  let request = lessonLoad.begin(topicID: scope.topicID, mount: scope.mount) else { return }
            let loaded = (try? repository.loadTopic(id: request.topicID)).flatMap {
                $0.index.id == request.topicID ? $0 : nil
            }
            guard isCurrentLessonScope(scope) else { return }
            if lessonLoad.finish(request, value: loaded, isCancelled: Task.isCancelled), loaded != nil {
                recordStage(step: stepIndex, scope: scope)
            }
        }
        .sheet(item: $activeLookup) { token in
            if lookupCurrent(token) {
                InlineWordLookupSheet(admission: token, parentCurrent: { lookupCurrent(token) })
                    .id(token.id)
            } else {
                VStack(spacing: 12) {
                    Text(AppLanguage.localized("Saved data unavailable"))
                    Button(AppLanguage.localized("Back")) {
                        guard activeLookup?.id == token.id else { return }
                        activeLookup = nil
                    }
                }
            }
        }
        .fullScreenCover(item: $activeSession, onDismiss: sessionDismissed) { presentation in
            if activeSession?.id == presentation.id && presentedSessionID == presentation.id &&
               presentation.parentVisit == parentVisit && presentation.retryGeneration == retryGeneration &&
               allowsPresentation(presentation.owner) {
                // The child exercise writer has its own separate durability gate.
                GrammarExercisePlayerView(
                    repository: repository,
                    scopeType: presentation.launch.scopeType,
                    targetId: presentation.launch.targetId,
                    masteryParentPresentationID: presentation.masteryTest == nil ? nil : presentation.id,
                    masteryAvailable: { proof in canQueueMastery(proof, from: presentation) },
                    onTakeMasteryTest: { proof in queueMastery(proof, from: presentation) }
                )
                .id(presentation.id)
            } else {
                VStack(spacing: 12) {
                    Text(AppLanguage.localized("Saved data unavailable"))
                    Button(AppLanguage.localized("Back")) { activeSession = nil }
                }
            }
        }
    }

    @ViewBuilder
    private func practiceAndMasteryCard(detail: GrammarTopicDetail, scope: LoadScope) -> some View {
        let mask = topicProgress?.lessonStageMask ?? 0
        let totalPractice = detail.practice.count
        let donePractice = (0..<totalPractice).count(where: { (mask & (1 << (4 + $0))) != 0 })
        let stageInfo: [(title: String, subtitle: String)] = [
            (AppLanguage.localized("Recognition"), AppLanguage.localized("Spot the right form")),
            (AppLanguage.localized("Controlled Practice"), AppLanguage.localized("Guided gap-fills & choices")),
            (AppLanguage.localized("Sentence Building"), AppLanguage.localized("Build & fix sentences")),
            (AppLanguage.localized("Free Writing"), AppLanguage.localized("Use the rule in your own words")),
        ]

        AppCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    Text(AppLanguage.localized("Practice & Mastery Check"))
                        .font(.headline)
                    Spacer()
                    if totalPractice > 0 {
                        Text("\(donePractice)/\(totalPractice) \(AppLanguage.localized("done"))")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(donePractice == totalPractice ? AppTheme.success : AppTheme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background((donePractice == totalPractice ? AppTheme.success : AppTheme.accent).opacity(0.14), in: Capsule())
                    }
                }

                if totalPractice > 0 {
                    ProgressView(value: Double(donePractice), total: Double(max(1, totalPractice)))
                        .tint(donePractice == totalPractice ? AppTheme.success : AppTheme.accent)
                }

                VStack(spacing: 8) {
                    ForEach(Array(detail.practice.enumerated()), id: \.element.id) { idx, ex in
                        let info = stageInfo[safe: idx] ?? (title: AppLanguage.localized("Practice \(idx + 1)"), subtitle: "")
                        let done = (mask & (1 << (4 + idx))) != 0
                        let locked = !settings.plusActive && ex.items.contains(where: { $0.type == .freeWrite })
                        Button {
                            guard settings.plusActive || StudyPlanOfferPolicy.offersEnabled ||
                                !ex.items.contains(where: { $0.type == .freeWrite }) else { return }
                            launchSession(scopeType: "practice", targetId: ex.id, scope: scope)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(done ? AppTheme.success.opacity(0.16) : (locked ? AppTheme.cardSubtle : AppTheme.accentSoft))
                                        .frame(width: 34, height: 34)
                                    if done {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(AppTheme.success)
                                    } else if locked {
                                        Image(systemName: "lock.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(AppTheme.textSecondary)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(AppTheme.textPrimary)
                                    let detailLine = info.subtitle.isEmpty
                                        ? String(format: AppLanguage.localized("%d exercises"), ex.items.count)
                                        : "\(ex.items.count) · \(info.subtitle)"
                                    Text(detailLine)
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if done {
                                    Text(AppLanguage.localized("Done"))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(AppTheme.success)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(AppTheme.success.opacity(0.12), in: Capsule())
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.cardSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.adaptivePlain)
                        .disabled(!canAct(scope) || (locked && !StudyPlanOfferPolicy.offersEnabled))
                    }
                }

                if let test = detail.test, GrammarMasteryTestIdentity.capture(detail) != nil {
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: (topicProgress?.passed == true) ? "checkmark.seal.fill" : "trophy.fill")
                                .font(.title3)
                                .foregroundStyle((topicProgress?.passed == true) ? AppTheme.success : AppTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppLanguage.localized("Topic Mastery Test"))
                                    .font(.subheadline.weight(.bold))
                                let best = topicProgress?.bestScorePct ?? 0
                                let meta = best > 0
                                    ? String(format: AppLanguage.localized("Pass mark: %d%% · Best: %d%%"), Int(test.passMark * 100), best)
                                    : String(format: AppLanguage.localized("Pass mark: %d%%"), Int(test.passMark * 100))
                                Text(meta)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                            }
                            Spacer()
                        }
                        if stepIndex != steps.count - 1 {
                            Button {
                                launchSession(scopeType: "topic_test", targetId: detail.index.id, scope: scope)
                            } label: {
                                Label(
                                    topicProgress?.passed == true
                                        ? AppLanguage.localized("Retake Mastery Test")
                                        : AppLanguage.localized("Take Mastery Test"),
                                    systemImage: "play.fill"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .disabled(!canAct(scope))
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var mayReopenRetiredVisit: Bool {
        visit.permitsFreshRoute(
            observed: observedOwner, foreground: foreground, visible: lessonVisible,
            cleanStorage: !stageWriteUnconfirmed && !modelContext.hasChanges,
            modalIdle: activeLookup == nil && activeSession == nil && presentedSessionID == nil &&
                masterySuccessor.pending == nil
        )
    }

    private var retiredVisitPanel: some View {
        let expectedParent = parentVisit
        let expectedOwner = visit.owner
        let expectedStep = GrammarLessonStepAction(navigation: stepNavigation, step: stepIndex)
        return VStack(spacing: 12) {
            Label(AppLanguage.localized("Lesson unavailable"), systemImage: "text.book.closed")
                .font(.headline)
            if stageWriteUnconfirmed {
                Text(AppLanguage.localized("Could not save this practice"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            if mayReopenRetiredVisit {
                Button(AppLanguage.localized("Retry lesson")) {
                    // Recheck against the currently mounted child, not the
                    // earlier render. No stale save, mastery or modal is replayed.
                    guard parentVisit == expectedParent, visit.owner == expectedOwner,
                          expectedStep.matches(navigation: stepNavigation, step: stepIndex),
                          mayReopenRetiredVisit else { return }
                    let step = expectedStep.step
                    lessonVisible = false
                    let oldMount = lessonLoad.mount
                    lessonLoad.revoke(oldMount)
                    retireActions()
                    onReopen(step)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            } else {
                Text(AppLanguage.localized("Close this screen and try again."))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
            Button(AppLanguage.localized("Back")) {
                guard lessonVisible, parentVisit == expectedParent else { return }
                dismiss()
            }
            .buttonStyle(.adaptiveBordered)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .padding(16)
    }

    private func isCurrentLessonScope(_ scope: LoadScope) -> Bool {
        scope.topicID.utf8.elementsEqual(topicId.utf8) &&
            scope.retryGeneration == retryGeneration &&
            lessonLoad.isMounted(scope.mount) &&
            settings.studyMode.supportsEnglishPractice
    }

    private func canNavigate(_ scope: LoadScope) -> Bool {
        lessonVisible && isCurrentLessonScope(scope) &&
            visit.allows(scope.owner, observed: observedOwner, foreground: foreground) &&
            activeLookup == nil && activeSession == nil && presentedSessionID == nil &&
            masterySuccessor.pending == nil
    }

    private func canAct(_ scope: LoadScope) -> Bool {
        canNavigate(scope) && !stageWriteUnconfirmed
    }

    private func allowsPresentation(_ owner: GrammarLessonVisitOrigin) -> Bool {
        !stageWriteUnconfirmed && visit.allows(owner, observed: observedOwner, foreground: foreground)
    }

    private func retireActions() {
        visit.revoke()
        parentVisit = UUID()
        stepNavigation = UUID()
        masterySuccessor.cancel()
        activeLookup = nil
        activeSession = nil
    }

    private func lookupHandler(_ scope: LoadScope) -> ((String) -> Void)? {
        guard canAct(scope), let dictionaryRepository else { return nil }
        let displayedStep = stepIndex
        let displayedNavigation = stepNavigation
        let displayedParent = parentVisit
        let repositoryID = ObjectIdentifier(dictionaryRepository)
        return { word in
            guard canAct(scope), let owner = scope.owner,
                  displayedStep == stepIndex, displayedNavigation == stepNavigation, displayedParent == parentVisit,
                  self.dictionaryRepository.map({ ObjectIdentifier($0) }) == repositoryID,
                  !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            stepNavigation = UUID()
            activeLookup = .init(id: UUID(), word: word, owner: owner, parentVisit: parentVisit,
                                 retryGeneration: retryGeneration, step: stepIndex,
                                 stepNavigation: stepNavigation, dictionaryRepositoryID: repositoryID)
        }
    }

    private func lookupCurrent(_ token: GrammarInlineLookupAdmission) -> Bool {
        allowsPresentation(token.owner) && activeSession == nil && presentedSessionID == nil &&
            masterySuccessor.pending == nil &&
            token.matches(active: activeLookup, owner: observedOwner, parentVisit: parentVisit,
                          retryGeneration: retryGeneration, step: stepIndex, stepNavigation: stepNavigation,
                          repositoryID: dictionaryRepository.map { ObjectIdentifier($0) }, foreground: foreground)
    }

    private func launchSession(scopeType: String, targetId: String, scope: LoadScope) {
        guard canAct(scope), canPresentProgress, let owner = scope.owner, let detail else { return }
        let index = detail.practice.firstIndex(where: { $0.id.utf8.elementsEqual(targetId.utf8) })
        let admitted = scopeType == "practice" ? index != nil :
            (scopeType == "topic_test" && GrammarMasteryTestIdentity.capture(detail) != nil && detail.index.id.utf8.elementsEqual(targetId.utf8))
        guard admitted else { return }
        let presentation = LessonSessionPresentation(owner: owner,
            launch: GrammarSessionLaunch(scopeType: scopeType, targetId: targetId),
            parentVisit: parentVisit, retryGeneration: retryGeneration,
            practiceStageIndex: scopeType == "practice" ? index : nil,
            masteryTest: scopeType == "practice" ? GrammarMasteryTestIdentity.capture(detail) : nil)
        stepNavigation = UUID()
        presentedSessionID = presentation.id
        activeSession = presentation
    }

    private func canQueueMastery(_ proof: GrammarPracticeCompletionReceipt, from presentation: LessonSessionPresentation) -> Bool {
        guard masterySuccessor.pending == nil, activeSession?.id == presentation.id,
              presentedSessionID == presentation.id, presentation.parentVisit == parentVisit,
              presentation.retryGeneration == retryGeneration, allowsPresentation(presentation.owner),
              activeLookup == nil, presentation.launch.scopeType == "practice",
              proof.parentPresentationID == presentation.id, proof.round.route.scope == "practice",
              proof.round.route.target.utf8.elementsEqual(presentation.launch.targetId.utf8),
              proof.round.route.repository == ObjectIdentifier(repository), proof.owner == presentation.owner.launch,
              proof.stageIndex == presentation.practiceStageIndex, let test = presentation.masteryTest,
              Data(proof.topicID.utf8) == test.topicID, Data(proof.unitID.utf8) == test.unitID,
              Data(proof.levelID.utf8) == test.levelID else { return false }
        return true
    }

    private func queueMastery(_ proof: GrammarPracticeCompletionReceipt, from presentation: LessonSessionPresentation) -> Bool {
        guard canQueueMastery(proof, from: presentation), let test = presentation.masteryTest,
              let fresh = try? repository.loadTopic(id: topicId),
              GrammarMasteryTestIdentity.capture(fresh) == test else { return false }
        return masterySuccessor.queue(.init(parentVisit: parentVisit, retryGeneration: retryGeneration,
            owner: presentation.owner, proof: proof, test: test), activePresentation: presentedSessionID)
    }

    private func sessionDismissed() {
        // SwiftUI clears the presented item before onDismiss. Never let a
        // delayed duplicate callback clear a newer active successor cover.
        guard activeSession == nil else { return }
        let dismissedID = presentedSessionID
        presentedSessionID = nil
        masterySuccessor.observeDismissal(dismissedID)
        advanceMasterySuccessorIfReady()
    }

    private func advanceMasterySuccessorIfReady() {
        guard masterySuccessor.dismissed, let request = masterySuccessor.pending,
              lessonVisible, lessonLoad.mount != nil else { return }
        guard foreground, activeSession == nil, presentedSessionID == nil, activeLookup == nil,
              !stageWriteUnconfirmed, visit.allows(request.owner, observed: observedOwner, foreground: foreground),
              request.parentVisit == parentVisit, request.retryGeneration == retryGeneration,
              let fresh = try? repository.loadTopic(id: topicId),
              let test = GrammarMasteryTestIdentity.capture(fresh), test == request.test,
              fresh.practice.indices.contains(request.proof.stageIndex),
              fresh.practice[request.proof.stageIndex].id.utf8.elementsEqual(request.proof.round.route.target.utf8),
              let row = try? GrammarExerciseCompletionStorage.topic(in: ModelContext(modelContext.container),
                  id: fresh.index.id, unit: fresh.index.unitId, level: fresh.index.level, requireExisting: true),
              row.topicId.utf8.elementsEqual(fresh.index.id.utf8),
              row.unitId.utf8.elementsEqual(fresh.index.unitId.utf8),
              row.levelId.utf8.elementsEqual(fresh.index.level.utf8),
              row.lessonStageMask >= 0, (row.lessonStageMask & (1 << (4 + request.proof.stageIndex))) != 0
        else { masterySuccessor.cancel(); return }
        guard let admitted = masterySuccessor.consume(parentVisit: parentVisit, retryGeneration: retryGeneration,
            owner: observedOwner, test: test, ready: foreground && lessonVisible) else { return }
        let next = LessonSessionPresentation(owner: admitted.owner,
            launch: GrammarSessionLaunch(scopeType: "topic_test", targetId: fresh.index.id),
            parentVisit: parentVisit, retryGeneration: retryGeneration)
        stepNavigation = UUID()
        presentedSessionID = next.id
        activeSession = next
    }

    private func retryLesson(_ failedRequest: LessonLoad.Request, scope: LoadScope) {
        guard canNavigate(scope),
              lessonLoad.prepareRetry(for: failedRequest, topicID: scope.topicID, mount: scope.mount) else { return }
        retryGeneration = UUID()
        stepNavigation = UUID()
    }

    private func backFromUnavailable(_ failedRequest: LessonLoad.Request, scope: LoadScope) {
        guard canNavigate(scope),
              lessonLoad.failedRequest(for: scope.topicID, mount: scope.mount) == failedRequest,
              lessonLoad.revoke(scope.mount) else { return }
        dismiss()
    }

    private func selectStep(_ step: Int, rendered: GrammarLessonStepAction, scope: LoadScope) {
        // A clean current read-only visit may move between notes even if a
        // previous write was unconfirmed. Only recordStage may count exposure.
        guard canNavigate(scope), detail != nil,
              rendered.matches(navigation: stepNavigation, step: stepIndex),
              steps.indices.contains(step), step != stepIndex else { return }
        stepNavigation = UUID()
        stepIndex = step
        recordStage(step: step, scope: scope)
    }

    private func recordStage(step: Int, scope: LoadScope) {
        guard !Task.isCancelled, canAct(scope), let detail else { return }
        let confirmed = GrammarLessonStageWriter.record(
            context: modelContext, topicID: detail.index.id, unitID: detail.index.unitId,
            levelID: detail.index.level, step: step,
            stillCurrent: { !Task.isCancelled && canAct(scope) }
        )
        if !confirmed { stageWriteUnconfirmed = true }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
