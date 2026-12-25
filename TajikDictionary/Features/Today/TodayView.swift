import SwiftData
import SwiftUI
import UIKit

struct TodayDashboardReceipt {
    let origin: WordGameLaunchOrigin
    let visit: UUID
    let dictionaryModeActivation: UUID

    func matches(_ current: Self?) -> Bool {
        guard let current else { return false }
        return visit == current.visit && dictionaryModeActivation == current.dictionaryModeActivation &&
            ProgressSummaryReceipt.matches(origin, current.origin)
    }
}

/// The visible activity and explicit tap use the same current plan. Known-only
/// timed Recall is never the default Home route: a fresh learner needs a
/// real level check or bundled vocabulary round, not eight saved words first.
enum TodayHomeStartPlan: Equatable {
    case levelTest
    case vocabulary(starter: Bool)

    static func resolve(mode: DictionaryMode, hasPlacement: Bool,
                        placementAvailable: Bool, hasCompletedRound: Bool) -> Self {
        if mode.supportsEnglishPractice && !hasPlacement && placementAvailable && !hasCompletedRound {
            return .levelTest
        }
        return .vocabulary(starter: !hasCompletedRound)
    }

    static let vocabularyRoundSize = 5

    var activityKey: String {
        switch self {
        case .levelTest: "Level Test"
        case .vocabulary: "Vocabulary"
        }
    }

    var localizedActivity: String {
        switch self {
        case .levelTest: AppLanguage.localized("Level Test")
        case .vocabulary: AppLanguage.localized("Vocabulary")
        }
    }

    var symbol: String {
        switch self {
        case .levelTest: "graduationcap"
        case .vocabulary: "brain.head.profile"
        }
    }
}

/// A pending first appearance is not authority. Freeze the exact registered
/// physical mount before resolving the optional Environment origin, so a late
/// origin may complete this one mount but cannot bind a replacement learner.
enum TodayDashboardMountAdmission: Equatable {
    case uninitialized
    case pending(WordGameMountedOwner)
    case admitted(WordGameMountedOwner)
    case retired

    var pendingOwner: WordGameMountedOwner? {
        if case .pending(let owner) = self { return owner }
        return nil
    }

    var admittedOwner: WordGameMountedOwner? {
        if case .admitted(let owner) = self { return owner }
        return nil
    }

    mutating func begin(witness: WordGameMountedOwner?) {
        guard self == .uninitialized else { return }
        self = witness.map(Self.pending) ?? .retired
    }

    mutating func observe(witness: WordGameMountedOwner?, origin: WordGameLaunchOrigin?) {
        let expected: WordGameMountedOwner
        switch self {
        case .pending(let owner), .admitted(let owner): expected = owner
        case .uninitialized, .retired: return
        }
        guard let witness, ProgressSummaryReceipt.sameOwner(expected, witness) else {
            self = .retired
            return
        }
        if let origin {
            guard ProgressSummaryReceipt.sameOwner(expected, origin.owner) else {
                self = .retired
                return
            }
            self = .admitted(expected)
        }
    }
}

/// Generic Known includes either canonical stored KNOWN or the explicit skip
/// flag; it is not a claim that the learner manually marked a legacy row.
enum TodayRecordedWordState {
    static func row(entryID: Int64, language: String, headword: String, suspended: Bool,
                    markedKnown: Bool, rawState: String, masteryStage: Int, repetitions: Int,
                    reviewedAt: Date?, now: Date) -> HonestLearnerWordRow {
        let recordedReview = reviewedAt.flatMap { date -> Date? in
            date.timeIntervalSince1970.isFinite && date.timeIntervalSince1970 > 0 &&
                now.timeIntervalSince1970.isFinite && date <= now ? date : nil
        }
        return .init(entryId: entryID, lang: language, headword: headword,
            isSuspended: suspended || rawState.utf8.elementsEqual(VocabState.suspended.rawValue.utf8),
            isKnownSkipped: markedKnown || rawState.utf8.elementsEqual(VocabState.known.rawValue.utf8),
            masteryStage: (0...4).contains(masteryStage) ? masteryStage : 0,
            repetitions: max(0, repetitions), lastReviewedAt: recordedReview)
    }
}

/// Every projected personal row must still belong to this exact mounted
/// query context. Empty fresh stores are valid; stale/deleted rows are not.
@MainActor
enum TodayQueryRowsAdmission {
    static func allCurrent<Row: PersistentModel>(_ rows: [Row], context: ModelContext) -> Bool {
        rows.allSatisfy { $0.modelContext === context && !$0.isDeleted }
    }
}

/// Keep the complete mounted-query admission check. Only materialize error
/// snapshots that the existing rolling-window algorithm can actually use.
/// The same caller-supplied instant is used for projection and aggregation.
@MainActor
enum TodayRecentErrorProjection {
    private static let windowDays = 14

    static func snapshots(_ events: [ErrorEventRecord], now: Date) -> [ZeroWillpowerEngine.ErrorEventSnapshot] {
        let cutoff = now.addingTimeInterval(-Double(windowDays) * FsrsScheduler.daySeconds)
        return events.compactMap { event in
            guard event.createdAt >= cutoff else { return nil }
            return ZeroWillpowerEngine.ErrorEventSnapshot(
                category: event.category, source: event.source, itemId: event.itemId, createdAt: event.createdAt
            )
        }
    }

    static func patterns(_ events: [ErrorEventRecord], now: Date) -> [ZeroWillpowerEngine.RecurringErrorRemediation] {
        ZeroWillpowerEngine.detectRecurringErrorPatterns(events: snapshots(events, now: now),
                                                       windowDays: windowDays, now: now)
    }
}

/// Invalid/ambiguous history suppresses only optional lookup suggestions.
// Never merge conflicting stored rows into a fabricated lookup count.
enum TodayAutoCaptureProjection {
    static func candidateIds(
        history: [(entryId: Int64, lookupCount: Int)],
        existingFlashcardIds: Set<Int64>,
        autoLearnAll: Bool
    ) -> [Int64] {
        var counts: [Int64: Int] = [:]
        for row in history {
            guard row.entryId > 0,
                  counts.updateValue(row.lookupCount, forKey: row.entryId) == nil else {
                return []
            }
        }
        return ZeroWillpowerEngine.autoCaptureCandidateIds(
            lookupCountsByEntryId: counts,
            existingFlashcardIds: existingFlashcardIds,
            autoLearnAll: autoLearnAll
        )
    }
}

/// Optional suggested practice never bypasses the existing-card admission.
enum TodayPriorityProjection {
    struct Row: Equatable {
        let progress: WordProgressSnapshot
        let lang: String
        let headword: String
        let preview: String
        let suspended: Bool
        let markedKnown: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.progress == rhs.progress &&
                lhs.lang.utf8.elementsEqual(rhs.lang.utf8) &&
                lhs.headword.utf8.elementsEqual(rhs.headword.utf8) &&
                lhs.preview.utf8.elementsEqual(rhs.preview.utf8) &&
                lhs.suspended == rhs.suspended && lhs.markedKnown == rhs.markedKnown
        }

        func matches(_ candidate: WordCardCandidate) -> Bool {
            progress.entryId == candidate.entryId &&
                lang.utf8.elementsEqual(candidate.language.rawValue.utf8) &&
                headword.utf8.elementsEqual(candidate.headword.utf8) &&
                preview.utf8.elementsEqual(candidate.preview.utf8)
        }
    }

    enum Kind: Equatable { case comeback, due }

    struct Offers {
        let comeback: [Row]?
        let due: [Row]

        func rows(for kind: Kind) -> [Row]? {
            switch kind {
            case .comeback: comeback
            case .due: due
            }
        }
    }

    static func eligible(_ rows: [Row], base: Language, now: Date) -> [Row] {
        // The actual Word Trainer rejects duplicate progress anywhere in the
        // mounted store. Do not narrow first and accidentally hide ambiguity.
        guard Set(rows.map { $0.progress.entryId }).count == rows.count else { return [] }
        return rows.filter { row in
            let card = row.progress
            guard card.entryId > 0, row.lang.utf8.elementsEqual(base.rawValue.utf8),
                  !row.suspended, !row.markedKnown, !card.isKnownSkipped,
                  !row.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !row.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let reviewed = card.lastReviewedAt,
                  reviewed.timeIntervalSince1970.isFinite, reviewed.timeIntervalSince1970 > 0,
                  reviewed <= now, card.nextReviewAt.timeIntervalSince1970.isFinite,
                  card.stabilityDays.isFinite, card.stabilityDays >= 0,
                  (0..<Int.max).contains(card.repetitions), (0..<Int.max).contains(card.lapses),
                  (0...4).contains(card.masteryStage) else { return false }
            return true
        }.sorted { $0.progress.entryId < $1.progress.entryId }
    }

    static func offers(rows: [Row], logs: [DailyStudySnapshot], base: Language,
                       dailyGoal: Int, dueLimit: Int, now: Date) -> Offers {
        let selected = eligible(rows, base: base, now: now)
        let cards = selected.map(\.progress)
        let byID = Dictionary(uniqueKeysWithValues: selected.map { ($0.progress.entryId, $0) })
        let comeback = ZeroWillpowerEngine.buildComebackPlan(cards: cards, logs: logs, now: now)
        let dueCap = ZeroWillpowerEngine.effectiveDueCap(dailyGoal: dailyGoal, isComebackMode: comeback != nil)
        let due = ZeroWillpowerEngine.capVisibleDueQueue(cards: cards, now: now, cap: dueCap)
        return .init(comeback: comeback.map { $0.cardIds.compactMap { byID[$0] } },
            due: due.prefix(max(0, min(dueCap, dueLimit))).compactMap { byID[$0.entryId] })
    }

    static func lookupSuggestions(history: [(entryId: Int64, lang: String, lookupCount: Int)],
                                  base: Language, existingFlashcardIDs: Set<Int64>,
                                  autoLearnAll: Bool) -> [Int64] {
        guard history.allSatisfy({ $0.entryId > 0 }),
              Set(history.map { $0.entryId }).count == history.count else { return [] }
        return TodayAutoCaptureProjection.candidateIds(
            history: history.filter { $0.lang.utf8.elementsEqual(base.rawValue.utf8) }
                .map { (entryId: $0.entryId, lookupCount: $0.lookupCount) },
            existingFlashcardIds: existingFlashcardIDs, autoLearnAll: autoLearnAll)
    }

    static func qualifies(requested: [Row], current: [Row], candidates: [WordCardCandidate]) -> Bool {
        guard !requested.isEmpty, requested == current, candidates.count == requested.count,
              Set(requested.map { $0.progress.entryId }).count == requested.count else { return false }
        let byID = Dictionary(grouping: candidates, by: \.entryId)
        return requested.allSatisfy { row in
            guard let matches = byID[row.progress.entryId], matches.count == 1,
                  let candidate = matches.first else { return false }
            return row.matches(candidate)
        }
    }
}

@MainActor
struct TodayView: View {
    private struct TodayWordOfTheDay {
        let entry: Entry
        let preview: String
        let imageKey: String?
    }

    let onContinuePractice: (Int, Bool) -> Bool
    var onStartComeback: ([Int64]) -> Void = { _ in }
    let onOpenSearch: () -> Void
    let onOpenListening: () -> Void
    let onOpenReader: () -> Void
    var onOpenYou: () -> Void = {}
    var onOpenGrammarFsrsReview: () -> Void = {}
    var onOpenGrammarUnit: (String) -> Void = { _ in }
    var onOpenGradedReader: () -> Void = {}
    var onOpenWritingStudio: () -> Void = {}
    var onOpenPronunciationLab: () -> Void = {}
    var onOpenFluencySprint: () -> Void = {}
    var onStartPlacement: (() -> Bool)? = nil
    var onRetryHomeMount: (() -> Bool)? = nil
    var onOpenGrammarTopic: (String) -> Void = { _ in }
    var embeddedInDictionary: Bool = false
    // If the pictured word is absent, the one top home placement follows
    // the first genuine learning card instead (never a duplicate).
    var dictionaryWordBannerFallback: Bool = false
    /// Optional LU-01–05 controller; stays `nil` in production while editorial HOLD is active.
    var lookupToUseController: LookupToUseSessionController? = nil

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(SettingsStore.self) private var settings
    @Query private var flashcards: [FlashcardProgress]
    @Query(sort: \HistoryItem.viewedAt, order: .reverse) private var history: [HistoryItem]
    @Query private var dailyLogs: [DailyStudyLog]
    @Query private var grammarProgress: [GrammarTopicProgressRecord]
    @Query(sort: \ErrorEventRecord.createdAt, order: .reverse) private var errorEvents: [ErrorEventRecord]

    @State private var selectedCards = 5
    @State private var wordOfTheDay: TodayWordOfTheDay?
    @State private var revealedWotdL1 = false
    @State private var mountAdmission: TodayDashboardMountAdmission = .uninitialized
    @State private var homeStartRejected = false
    @State private var dashboardVisit: UUID?
    @State private var dashboardVisible = false
    @State private var showFluencyOptions = false
    @State private var suggestionRequest: UUID?
    @State private var suggestionTask: Task<Void, Never>?
    @State private var suggestionRefresh = UUID()
    @State private var grammarEvidenceRetry = UUID()
    @State private var grammarEvidenceRead: GrammarEvidenceRead?
    @State private var grammarEvidenceFailed: GrammarEvidenceRequest?
    // Only the immutable small identity index is retained, not the decoded course body.
    @State private var grammarCourseTargets: [GrammarRoadmapActionPolicy.TopicIdentity]?

    private struct GrammarEvidenceRequest: Equatable {
        let receipt: TodayDashboardReceipt
        let revision: UUID
        let retry: UUID
        let scheduled: [GrammarRoadmapActionPolicy.TopicIdentity]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.receipt.matches(rhs.receipt) && lhs.revision == rhs.revision &&
                lhs.retry == rhs.retry && lhs.scheduled == rhs.scheduled
        }
    }
    private struct GrammarEvidenceRead {
        let request: GrammarEvidenceRequest
        let targets: [GrammarRoadmapActionPolicy.TopicIdentity]
        let proofs: GrammarRecordedEvidence.Map
    }

    private var habit: WeeklyHabitProgress {
        ZeroWillpowerEngine.computeWeeklyHabit(logs: dailyLogs.map(\.snapshot), goalDays: settings.weeklyGoalDays)
    }

    private func priorityRow(_ card: FlashcardProgress) -> TodayPriorityProjection.Row {
        .init(progress: card.snapshot, lang: card.lang, headword: card.headword, preview: card.preview,
            suspended: card.isSuspended || card.vocabState.utf8.elementsEqual(VocabState.suspended.rawValue.utf8),
            // A scheduled FSRS KNOWN state may still need review; only the
            // learner's explicit skip flag excludes it from active practice.
            markedKnown: card.isKnownSkipped)
    }

    private func priorityOffers(for mode: DictionaryMode, now: Date = .now) -> TodayPriorityProjection.Offers {
        TodayPriorityProjection.offers(rows: flashcards.map(priorityRow), logs: dailyLogs.map(\.snapshot),
            base: mode.base, dailyGoal: settings.dailyGoal, dueLimit: selectedCards, now: now)
    }

    private var grammarEvidenceRequest: GrammarEvidenceRequest? {
        guard let receipt = currentDashboardReceipt, settings.studyMode.supportsEnglishPractice,
              !modelContext.hasChanges else { return nil }
        let groups = Dictionary(grouping: grammarProgress, by: \.topicId)
        let scheduled = groups.values.compactMap { matches -> GrammarRoadmapActionPolicy.TopicIdentity? in
            guard matches.count == 1, let row = matches.first,
                  row.nextReviewAt?.timeIntervalSinceReferenceDate.isFinite == true else { return nil }
            return GrammarRecordedEvidence.identity(row)
        }.sorted { $0.topicID.utf8.lexicographicallyPrecedes($1.topicID.utf8) }
        guard !scheduled.isEmpty, scheduled.count <= GrammarRecordedEvidence.maximumTargets else { return nil }
        return .init(receipt: receipt, revision: settings.grammarEvidenceRevision, retry: grammarEvidenceRetry,
                     scheduled: scheduled)
    }

    private func loadGrammarEvidence(_ request: GrammarEvidenceRequest?) async {
        guard let request, grammarEvidenceRequest == request else { return }
        let targets: [GrammarRoadmapActionPolicy.TopicIdentity]
        if let cached = grammarCourseTargets {
            targets = cached
        } else {
            // No grammar body is decoded for a fresh learner or unscheduled store.
            guard let course = try? GrammarRepository().loadIndex(),
                  let exact = GrammarRecordedEvidence.courseTargets(course) else {
                if !Task.isCancelled, grammarEvidenceRequest == request { grammarEvidenceFailed = request }
                return
            }
            guard !Task.isCancelled, grammarEvidenceRequest == request else { return }
            grammarCourseTargets = exact
            targets = exact
        }
        let reader = ModelContext(modelContext.container)
        reader.autosaveEnabled = false
        var proofs: GrammarRecordedEvidence.Map = [:]
        do {
            for (index, identity) in request.scheduled.enumerated() where targets.contains(identity) {
                if index.isMultiple(of: 8) {
                    await Task.yield()
                    guard !Task.isCancelled, grammarEvidenceRequest == request else { return }
                }
                let target = GrammarRecordedEvidence.Target(.topic, identity.topicID)
                proofs[target] = try GrammarRecordedEvidence.read(target, in: reader, includeBest: false)
            }
            guard !Task.isCancelled, grammarEvidenceRequest == request else { return }
            grammarEvidenceRead = .init(request: request, targets: targets, proofs: proofs)
            grammarEvidenceFailed = nil
        } catch {
            guard !Task.isCancelled, grammarEvidenceRequest == request else { return }
            grammarEvidenceRead = nil
            grammarEvidenceFailed = request
        }
    }

    private var dueGrammarTopics: [GrammarTopicProgressRecord] {
        guard let read = grammarEvidenceRead, grammarEvidenceRequest == read.request else { return [] }
        let scoped = GrammarRecordedEvidence.scopedRows(grammarProgress, available: read.targets)
        return GrammarRecordedEvidence.sortedDue(scoped, now: .now, evidence: read.proofs)
    }

    private func openConfirmedGrammarReview(_ rendered: TodayDashboardReceipt,
                                            due: [GrammarRoadmapActionPolicy.TopicIdentity]) {
        guard rendered.matches(currentDashboardReceipt), !due.isEmpty,
              let read = grammarEvidenceRead, grammarEvidenceRequest == read.request else { return }
        let reader = ModelContext(modelContext.container)
        reader.autosaveEnabled = false
        do {
            // Refresh exact current scheduled rows at the explicit tap; no
            // unbounded attempt history is loaded and no new due set is adopted.
            let rows = try GrammarRecordedEvidence.readRows(in: reader, targets: read.targets)
            let now = Date.now
            var proofs: GrammarRecordedEvidence.Map = [:]
            for row in rows where row.nextReviewAt.map({ $0 <= now }) ?? false {
                let target = GrammarRecordedEvidence.Target(.topic, row.topicId)
                proofs[target] = try GrammarRecordedEvidence.read(target, in: reader, includeBest: false)
            }
            let confirmed = GrammarRecordedEvidence.sortedDue(rows, now: now, evidence: proofs)
                .map(GrammarRecordedEvidence.identity)
            guard rendered.matches(currentDashboardReceipt), grammarEvidenceRequest == read.request,
                  confirmed == due else { grammarEvidenceRetry = UUID(); return }
            onOpenGrammarFsrsReview()
        } catch {
            grammarEvidenceRetry = UUID()
        }
    }

    private var weakGrammarUnits: [String] {
        Array(Set(settings.diagnosticWeakGrammarUnitIds)).sorted()
    }

    private func autoCaptureIds(for mode: DictionaryMode) -> [Int64] {
        TodayPriorityProjection.lookupSuggestions(
            history: history.map { (entryId: $0.entryId, lang: $0.lang, lookupCount: $0.lookupCount) },
            base: mode.base, existingFlashcardIds: Set(flashcards.map(\.entryId)),
            autoLearnAll: settings.autoLearnAllLookups
        )
    }

    private var honestCounts: HonestLearnerCounts {
        let now = Date.now
        return ZeroWillpowerEngine.honestLearnerCounts(
            rows: flashcards.map {
                TodayRecordedWordState.row(entryID: $0.entryId, language: $0.lang, headword: $0.headword,
                    suspended: $0.isSuspended, markedKnown: $0.isKnownSkipped, rawState: $0.vocabState,
                    masteryStage: $0.masteryStage, repetitions: $0.repetitions,
                    reviewedAt: $0.lastReviewedAt, now: now)
            }
        )
    }

    private var todayReviewedCount: Int {
        ZeroWillpowerEngine.todayReviewedCount(logs: dailyLogs.map(\.snapshot))
    }

    private var shouldShowPost50RestCue: Bool {
        ZeroWillpowerEngine.shouldShowPost50RestCue(todayReviewed: todayReviewedCount)
    }

    private var weeklyDenominatorDays: Int {
        ZeroWillpowerEngine.honestWeeklyDenominator(goalDays: habit.goalDays)
    }

    private var currentOrigin: WordGameLaunchOrigin? {
        ProgressSummaryReceipt.currentOrigin(settings: settings, context: modelContext, mountedOrigin: mountedOrigin)
    }

    private var personalRowsCurrent: Bool {
        TodayQueryRowsAdmission.allCurrent(flashcards, context: modelContext) &&
        TodayQueryRowsAdmission.allCurrent(history, context: modelContext) &&
        TodayQueryRowsAdmission.allCurrent(dailyLogs, context: modelContext) &&
        TodayQueryRowsAdmission.allCurrent(grammarProgress, context: modelContext) &&
        TodayQueryRowsAdmission.allCurrent(errorEvents, context: modelContext)
    }

    // This witness alone grants no presentation/write authority. It only
    // records that a verified registered physical mount existed before an
    // optional Environment receipt became available.
    private var initialMountWitness: WordGameMountedOwner? {
        let id = settings.activeProfileId
        let rows = settings.profiles.filter { $0.id == id }
        let containerID = ObjectIdentifier(modelContext.container)
        guard rows.count == 1, let profile = rows.first, profile.id.utf8.elementsEqual(id.utf8),
              settings.registeredModelContainerID(for: id) == containerID else { return nil }
        return .init(settingsID: ObjectIdentifier(settings), profileID: profile.id, createdAtMs: profile.createdAtMs,
            kind: profile.kind, activation: settings.savedWordActivation,
            contextID: ObjectIdentifier(modelContext), containerID: containerID)
    }

    private func reconcileMount() {
        guard dashboardVisible else { return }
        let isActive = scenePhase == .active && UIApplication.shared.applicationState == .active
        mountAdmission.observe(witness: initialMountWitness, origin: isActive ? currentOrigin : nil)
    }

    private func retryHomeMount() {
        reconcileMount()
        if currentDashboardReceipt != nil { return }
        // An explicit fresh view remount only; this old mount cannot adopt a
        // replacement learner or launch an activity using a new origin.
        if onRetryHomeMount?() == true { return }
        homeStartRejected = true
    }

    private var currentDashboardReceipt: TodayDashboardReceipt? {
        guard dashboardVisible, let dashboardVisit, let mountedDashboardOwner = mountAdmission.admittedOwner,
              let witness = initialMountWitness, ProgressSummaryReceipt.sameOwner(mountedDashboardOwner, witness),
              let origin = currentOrigin,
              scenePhase == .active, UIApplication.shared.applicationState == .active,
              ProgressSummaryReceipt.sameOwner(mountedDashboardOwner, origin.owner),
              personalRowsCurrent else { return nil }
        return .init(origin: origin, visit: dashboardVisit, dictionaryModeActivation: settings.dictionaryModeActivation)
    }

    private func perform(_ rendered: TodayDashboardReceipt, _ action: () -> Void) {
        guard rendered.matches(currentDashboardReceipt) else { return }
        action()
    }

    private func cancelSuggestion() {
        suggestionRequest = nil
        suggestionTask?.cancel()
        suggestionTask = nil
    }

    private func confirmedPriorityRows(_ requested: [TodayPriorityProjection.Row],
                                       mode: DictionaryMode) -> [TodayPriorityProjection.Row]? {
        let reader = ModelContext(modelContext.container)
        reader.autosaveEnabled = false
        var rows: [TodayPriorityProjection.Row] = []
        for row in requested {
            let id = row.progress.entryId
            var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
            descriptor.fetchLimit = 2
            guard let found = try? reader.fetch(descriptor), found.count == 1,
                  let card = found.first else { return nil }
            rows.append(priorityRow(card))
        }
        // Keep the original requested order. Eligibility may not depend on
        // a stale UI row that changed while the dictionary read was suspended.
        let qualified = TodayPriorityProjection.eligible(rows, base: mode.base, now: .now)
        guard qualified.count == rows.count else { return nil }
        return rows
    }

    private func startSuggestedPractice(_ rendered: TodayDashboardReceipt,
                                        kind: TodayPriorityProjection.Kind,
                                        rows: [TodayPriorityProjection.Row], size: Int) {
        guard rendered.matches(currentDashboardReceipt), suggestionRequest == nil else { return }
        guard size == (kind == .comeback ? 5 : selectedCards),
              priorityOffers(for: rendered.origin.mode).rows(for: kind) == rows,
              kind != .due || !rows.isEmpty || !autoCaptureIds(for: rendered.origin.mode).isEmpty else {
            suggestionRefresh = UUID()
            return
        }
        // This button promises only practice. Without a verified existing
        // review set, the ordinary trainer remains available and never gets
        // an absent history-only ID disguised as an existing card.
        guard !rows.isEmpty, let repository else {
            _ = onContinuePractice(size, false)
            return
        }
        let token = UUID()
        suggestionRequest = token
        let ids = rows.map { $0.progress.entryId }
        suggestionTask = Task { @MainActor in
            let candidates = try? await repository.storedPracticeCandidates(forEntryIds: ids, mode: rendered.origin.mode)
            guard suggestionRequest == token else { return }
            suggestionRequest = nil
            suggestionTask = nil
            guard !Task.isCancelled, rendered.matches(currentDashboardReceipt),
                  self.repository.map({ ObjectIdentifier($0) }) == ObjectIdentifier(repository),
                  size == (kind == .comeback ? 5 : selectedCards),
                  priorityOffers(for: rendered.origin.mode).rows(for: kind) == rows else { return }
            guard let current = confirmedPriorityRows(rows, mode: rendered.origin.mode),
                  current == rows, rendered.matches(currentDashboardReceipt) else { return }
            if let candidates, TodayPriorityProjection.qualifies(requested: rows, current: current, candidates: candidates) {
                onStartComeback(ids)
            } else {
                _ = onContinuePractice(size, false)
            }
        }
    }

    var body: some View {
        @Bindable var settings = settings
        let renderedGrammarRequest = grammarEvidenceRequest
        Group {
        if embeddedInDictionary {
            dashboardStack
        } else {
            NavigationStack {
                ScrollView {
                    dashboardStack
                        .padding(16)
                }
                .background(AppTheme.background)
                .navigationTitle(AppLanguage.localized("Today"))
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: Int64.self) { EntryDetailView(entryId: $0) }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        ModeSwitcher(mode: $settings.mode)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        HeaderProfileActions(onOpenYou: onOpenYou)
                    }
                }
                .task(id: settings.mode) {
                    revealedWotdL1 = false
                    if let entry = try? await repository?.illustratedWordOfTheDay() {
                        let preview = (try? await repository?.preview(id: entry.id, mode: settings.mode)) ?? ""
                        let imageKey = WordImageCatalog.shared.imageKey(for: entry.language, headword: entry.headword)
                        wordOfTheDay = TodayWordOfTheDay(entry: entry, preview: preview, imageKey: imageKey)
                    }
                }
            }
        }
        }
        .task(id: renderedGrammarRequest) {
            await loadGrammarEvidence(renderedGrammarRequest)
        }
        .onAppear {
            mountAdmission.begin(witness: initialMountWitness)
            dashboardVisible = true
            dashboardVisit = scenePhase == .active && UIApplication.shared.applicationState == .active ? UUID() : nil
            reconcileMount()
        }
        .onChange(of: initialMountWitness) { _, _ in reconcileMount() }
        .onChange(of: currentOrigin) { _, _ in cancelSuggestion(); reconcileMount() }
        .alert(AppLanguage.localized("Could not load this practice round"), isPresented: $homeStartRejected) {
            Button(AppLanguage.localized("OK"), role: .cancel) {}
        }
        .onDisappear {
            cancelSuggestion()
            dashboardVisible = false
            dashboardVisit = nil
            grammarEvidenceRead = nil
            grammarEvidenceFailed = nil
            showFluencyOptions = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            cancelSuggestion()
            dashboardVisit = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if dashboardVisible, scenePhase == .active {
                dashboardVisit = UUID()
                reconcileMount()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelSuggestion() }
            dashboardVisit = dashboardVisible && phase == .active && UIApplication.shared.applicationState == .active ? UUID() : nil
            if dashboardVisit != nil { reconcileMount() }
        }
    }

    @ViewBuilder
    private var dashboardStack: some View {
        if let rendered = currentDashboardReceipt {
            dashboardContent(rendered)
        } else if mountAdmission == .uninitialized {
            ProgressView().frame(maxWidth: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(AppLanguage.localized("Saved data unavailable"))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)
                if onRetryHomeMount != nil || mountAdmission.pendingOwner != nil {
                    Button(AppLanguage.localized("Retry")) { retryHomeMount() }
                        .buttonStyle(.adaptiveBordered)
                        .frame(minHeight: 44)
                } else {
                    Text(AppLanguage.localized("Close this screen and try again."))
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dashboardContent(_ rendered: TodayDashboardReceipt) -> some View {
        _ = suggestionRefresh
        let now = Date.now
        let recurringPatterns = TodayRecentErrorProjection.patterns(errorEvents, now: now)
        let priority = priorityOffers(for: rendered.origin.mode, now: now)
        let hasNewLookups = !autoCaptureIds(for: rendered.origin.mode).isEmpty
        let renderedSize = selectedCards
        let dueGrammarTopics = self.dueGrammarTopics.map(GrammarRecordedEvidence.identity)
        return VStack(alignment: .leading, spacing: 14) {
            if !embeddedInDictionary {
                Button { perform(rendered, onOpenSearch) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized("Search any word…"))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer()
                        Text(verbatim: settings.mode.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                    }
                    .padding(14)
                    .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(AppTheme.border.opacity(0.7), lineWidth: 1))
                }
                .buttonStyle(.adaptivePlain)
            }

                    if let lookupToUseController {
                        LookupToUseCard(controller: lookupToUseController)
                    }

                    if shouldShowPost50RestCue {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.6), borderColor: AppTheme.accent.opacity(0.3)) {
                            HStack(spacing: 10) {
                                Image(systemName: "moon.zzz.fill")
                                    .foregroundStyle(AppTheme.accent)
                                Text(AppLanguage.localized("50 items today. Sleep helps memory. Rest or keep practising."))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    fluencyRecipeCard(rendered)
                    if embeddedInDictionary && dictionaryWordBannerFallback {
                        InlineBannerAd(placement: .dictionaryHomeWord, admitted: {
                            rendered.matches(currentDashboardReceipt)
                        })
                    }

                    if !recurringPatterns.isEmpty {
                        AppCard(backgroundColor: Color.orange.opacity(0.08), borderColor: Color.orange.opacity(0.28)) {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Fix Your Recurring Mistakes", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                                    .font(.headline)
                                    .foregroundStyle(.orange)

                                ForEach(recurringPatterns.prefix(3)) { item in
                                    Button {
                                        guard rendered.matches(currentDashboardReceipt) else { return }
                                        if let topicId = item.grammarTopicId {
                                            onOpenGrammarTopic(topicId)
                                        } else if item.category.hasPrefix("pronunciation:") {
                                            onOpenPronunciationLab()
                                        } else {
                                            _ = onContinuePractice(selectedCards, false)
                                        }
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(AppTheme.textPrimary)
                                                Text("\(item.count) slips in the last 14 days — tap to drill")
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.textSecondary)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption2)
                                                .foregroundStyle(AppTheme.textSecondary)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.adaptivePlain)
                                }
                            }
                            .padding(16)
                        }
                    }

                    if !embeddedInDictionary, let wotd = wordOfTheDay {
                        NavigationLink {
                            EntryDetailView(entryId: wotd.entry.id)
                        } label: {
                            AppCard {
                                HStack(spacing: 14) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(AppLanguage.localized("Word of the day").uppercased())
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(AppTheme.accent)
                                        Text(wotd.entry.headword)
                                            .font(.title3.weight(.bold))
                                            .foregroundStyle(AppTheme.textPrimary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.65)
                                        if wotd.entry.language == .tajik {
                                            let latin = TajikTransliterator.toLatin(wotd.entry.headword)
                                            if !latin.isEmpty {
                                                Text("/\(latin)/")
                                                    .font(.caption.italic())
                                                    .foregroundStyle(AppTheme.accent)
                                                    .lineLimit(1)
                                                    .minimumScaleFactor(0.65)
                                            }
                                        }
                                        if !wotd.preview.isEmpty {
                                            let blurWotd = settings.immersionMode == .immersion && !revealedWotdL1
                                            HStack(spacing: 6) {
                                                Text(wotd.preview)
                                                    .font(.subheadline)
                                                    .foregroundStyle(AppTheme.textSecondary)
                                                    .lineLimit(2)
                                                    .blur(radius: blurWotd ? 5 : 0)
                                                if blurWotd {
                                                    Button("Reveal") {
                                                        revealedWotdL1 = true
                                                    }
                                                    .font(.caption2.bold())
                                                    .buttonStyle(.adaptiveBordered)
                                                }
                                            }
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if let imageKey = wotd.imageKey {
                                        WordIllustrationView(imageKey: imageKey, size: 84, cornerRadius: 14)
                                    }
                                }
                                .padding(14)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if let comeback = priority.comeback {
                        AppCard(backgroundColor: AppTheme.success.opacity(0.12), borderColor: AppTheme.success.opacity(0.3)) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(AppLanguage.localized("Welcome back! Nothing was lost."))
                                    .font(.headline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                Button(AppLanguage.localized("Practice")) {
                                    startSuggestedPractice(rendered, kind: .comeback, rows: comeback, size: 5)
                                }
                                .buttonStyle(.adaptiveBorderedProminent)
                                .disabled(suggestionRequest != nil)
                            }
                            .padding(16)
                        }
                    }

                    if let plan = settings.captureSprinterPlan(origin: rendered.origin, context: modelContext,
                                                               mountedOrigin: mountedOrigin)?.preimage.plan,
                       let daysLeft = plan.daysLeft(today: SettingsStore.todayEpochDay(now: now)) {
                        let exam = plan.exam.label
                        let detail = daysLeft == 0
                            ? AppLanguage.localized("Intensive practice (\(exam)): deadline passed (0 days left).")
                            : AppLanguage.localized("Sprinter (\(exam)): ~\(SettingsStore.sprinterDailyPace(daysLeft: daysLeft)) cards/day · \(daysLeft) days left")
                        AppCard(backgroundColor: AppTheme.accentSoft, borderColor: AppTheme.accent.opacity(0.3)) {
                            Text(verbatim: detail)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(AppTheme.onAccentSoft)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    AppCard(borderColor: AppTheme.accent.opacity(0.35)) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(anchorTitle(settings.routineAnchor))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.accent)

                            if let plan = settings.captureIfThenPlan(origin: rendered.origin, context: modelContext,
                                                                     mountedOrigin: mountedOrigin)?.preimage.displayText,
                               !plan.isEmpty {
                                Text(verbatim: AppLanguage.localized("Plan: \(plan)"))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(AppTheme.onAccentSoft)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }

                            Picker("Session", selection: $selectedCards) {
                                Text(AppLanguage.localized("30 sec (1 card)")).tag(1)
                                Text(AppLanguage.localized("1 min (5 cards)")).tag(5)
                                Text(AppLanguage.localized("3 min (10 cards)")).tag(10)
                            }
                            .pickerStyle(.segmented)

                            Button {
                                guard rendered.matches(currentDashboardReceipt) else { return }
                                _ = onContinuePractice(selectedCards, flashcards.isEmpty)
                            } label: {
                                Label(AppLanguage.localized("Start"), systemImage: "play.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.adaptiveBordered)
                            .accessibilityLabel(Text(verbatim: "\(AppLanguage.localized("Start")): \(AppLanguage.localized("Practice"))"))
                        }
                        .padding(16)
                    }

                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(AppLanguage.localized("Weekly Goal"))
                                    .font(.headline)
                                Spacer()
                                Text("Weekly streak: \(habit.weeklyStreakWeeks) wk")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(AppTheme.accent)
                            }
                            Text(String(format: AppLanguage.localized("%d of %d learning days this week"), habit.completedDaysThisWeek, weeklyDenominatorDays))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                            ProgressView(
                                value: Double(min(habit.completedDaysThisWeek, weeklyDenominatorDays)),
                                total: Double(weeklyDenominatorDays)
                            )
                            .tint(AppTheme.accent)
                            if habit.isPausedThisWeek {
                                Text(AppLanguage.localized("Paused safely — pick up anytime"))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.success)
                            }
                        }
                        .padding(16)
                    }

                    if embeddedInDictionary {
                        InlineBannerAd(placement: .dictionaryHomeWeeklyGoal, admitted: {
                            rendered.matches(currentDashboardReceipt)
                        })
                    }

                    if let failed = grammarEvidenceFailed, grammarEvidenceRequest == failed {
                        HStack {
                            Text(AppLanguage.localized("Saved data unavailable"))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.textSecondary)
                            Spacer()
                            Button(AppLanguage.localized("Retry")) { grammarEvidenceRetry = UUID() }
                                .buttonStyle(.adaptiveBordered)
                        }
                    }
                    if !dueGrammarTopics.isEmpty || !weakGrammarUnits.isEmpty {
                        AppCard(backgroundColor: AppTheme.accentSoft.opacity(0.38)) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    if !dueGrammarTopics.isEmpty {
                                        Text(
                                            dueGrammarTopics.count == 1
                                                ? String(format: AppLanguage.localized("%d grammar topic due"), 1)
                                                : String(format: AppLanguage.localized("%d grammar topics due"), dueGrammarTopics.count)
                                        )
                                        .font(.subheadline.weight(.bold))
                                        Text(AppLanguage.localized("Spaced FSRS review keeps rules active."))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    } else {
                                        Text(String(format: AppLanguage.localized("Diagnostic grammar focus: %@"), weakGrammarUnits.prefix(3).joined(separator: " · ")))
                                            .font(.subheadline.weight(.bold))
                                        Text(AppLanguage.localized("Jump straight into recommended units from your placement check."))
                                            .font(.caption)
                                            .foregroundStyle(AppTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                if !dueGrammarTopics.isEmpty {
                                    Button(AppLanguage.localized("Review")) {
                                        openConfirmedGrammarReview(rendered, due: dueGrammarTopics)
                                    }
                                    .buttonStyle(.adaptiveBorderedProminent)
                                } else if let firstWeak = weakGrammarUnits.first {
                                    Button(AppLanguage.localized("Practice")) {
                                        perform(rendered) { onOpenGrammarUnit(firstWeak) }
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                            .padding(14)
                        }
                    }

                    if hasNewLookups || !priority.due.isEmpty {
                        Button {
                            startSuggestedPractice(rendered, kind: .due, rows: priority.due, size: renderedSize)
                        } label: {
                            AppCard(backgroundColor: AppTheme.cardSubtle) {
                                HStack(spacing: 12) {
                                    Image(systemName: "sparkles")
                                        .foregroundStyle(AppTheme.secondary)
                                    Text(AppLanguage.localized("Practice"))
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                }
                                .padding(14)
                            }
                        }
                        .buttonStyle(.adaptivePlain)
                        .disabled(suggestionRequest != nil)
                    }

                    recordedCountsCard
            }
    }

    private var homeStartPlan: TodayHomeStartPlan {
        TodayHomeStartPlan.resolve(mode: settings.studyMode, hasPlacement: settings.hasCompletedPlacement,
            placementAvailable: onStartPlacement != nil,
            hasCompletedRound: dailyLogs.contains { $0.roundsCompleted > 0 })
    }

    private func fluencyRecipeCard(_ rendered: TodayDashboardReceipt) -> some View {
        let plan = homeStartPlan
        return AppCard(cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 4) {
                // Activity and Start are a single full-width accessible action;
                // there is no extra heading/large button stack on Home.
                Button {
                    guard rendered.matches(currentDashboardReceipt), homeStartPlan == plan else {
                        homeStartRejected = true
                        return
                    }
                    let admitted: Bool
                    switch plan {
                    case .levelTest:
                        admitted = onStartPlacement?() ?? false
                    case .vocabulary(let starter):
                        admitted = onContinuePractice(TodayHomeStartPlan.vocabularyRoundSize, starter)
                    }
                    homeStartRejected = !admitted
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Label(plan.localizedActivity, systemImage: plan.symbol)
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            Label(AppLanguage.localized("Start"), systemImage: "play.fill")
                                .font(.headline)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Label(plan.localizedActivity, systemImage: plan.symbol)
                                .font(.subheadline.weight(.semibold))
                            Label(AppLanguage.localized("Start"), systemImage: "play.fill")
                                .font(.headline)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .accessibilityLabel(Text(verbatim: "\(AppLanguage.localized("Start")): \(plan.localizedActivity)"))

                DisclosureGroup(isExpanded: $showFluencyOptions) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label(AppLanguage.localized("Study"), systemImage: "bolt.horizontal.fill")
                                .font(.headline)
                                .foregroundStyle(AppTheme.accent)
                            Spacer()
                            Menu {
                                ForEach(ImmersionMode.allCases) { mode in
                                    Button(mode.title) {
                                        perform(rendered) { settings.immersionMode = mode }
                                    }
                                }
                            } label: {
                                Text(settings.immersionMode.title)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(AppTheme.accentSoft, in: Capsule())
                                    .frame(minHeight: 44)
                            }
                        }

                        VStack(spacing: 8) {
                            Button { perform(rendered, onOpenGradedReader) } label: {
                                HStack {
                                    Image(systemName: "book.fill")
                                        .foregroundStyle(.blue)
                                    Text(AppLanguage.localized("Read"))
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider()

                            Button { perform(rendered, onOpenWritingStudio) } label: {
                                HStack {
                                    Image(systemName: "square.and.pencil")
                                        .foregroundStyle(.purple)
                                    Text(AppLanguage.localized("Check writing offline"))
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider()

                            Button { perform(rendered, onOpenFluencySprint) } label: {
                                HStack {
                                    Image(systemName: "hare.fill")
                                        .foregroundStyle(AppTheme.accent)
                                    Text(AppLanguage.localized("Quick Fluency Recall"))
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider()

                            Button {
                                perform(rendered) { _ = onContinuePractice(selectedCards, false) }
                            } label: {
                                HStack {
                                    Image(systemName: "brain.head.profile")
                                        .foregroundStyle(.orange)
                                    Text(AppLanguage.localized("Practice"))
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)

                            Divider()

                            Button { perform(rendered, onOpenPronunciationLab) } label: {
                                HStack {
                                    Image(systemName: "waveform")
                                        .foregroundStyle(AppTheme.accent)
                                    Text(AppLanguage.localized("Pronunciation"))
                                        .font(.caption.bold())
                                        .foregroundStyle(AppTheme.textPrimary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                        Button { perform(rendered, onOpenListening) } label: {
                            Label(AppLanguage.localized("Listening Practice"), systemImage: "headphones")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button { perform(rendered, onOpenReader) } label: {
                            Label(AppLanguage.localized("Contextual Reader"), systemImage: "book")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                } label: {
                    Label(AppLanguage.localized("Study"), systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var recordedCountsCard: some View {
        AppCard {
            let counts = honestCounts
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLanguage.localized("Recorded word counts"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        countStat(counts.known, title: AppLanguage.localized("Known"))
                        countStat(counts.mastered, title: AppLanguage.localized("Mastered"))
                        countStat(counts.appLearned, title: AppLanguage.localized("App-learned"))
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        countStat(counts.known, title: AppLanguage.localized("Known"))
                        countStat(counts.mastered, title: AppLanguage.localized("Mastered"))
                        countStat(counts.appLearned, title: AppLanguage.localized("App-learned"))
                    }
                }
            }
            .padding(16)
        }
    }

    private func countStat(_ value: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func anchorTitle(_ anchor: RoutineAnchor) -> String {
        switch anchor {
        case .morningTea: return AppLanguage.localized("After morning tea")
        case .commute: return AppLanguage.localized("On the commute")
        case .lunch: return AppLanguage.localized("Lunch break")
        case .evening: return AppLanguage.localized("Before sleep")
        }
    }
}
