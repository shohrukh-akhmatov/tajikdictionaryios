import Foundation
import SwiftData
import SwiftUI
import UIKit

struct StudyCard: Identifiable, Equatable {
    var id: Int64 { entryId }
    let entryId: Int64
    let language: Language
    let headword: String
    let preview: String
    let imageKey: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entryId == rhs.entryId && lhs.language == rhs.language &&
            lhs.headword.utf8.elementsEqual(rhs.headword.utf8) &&
            lhs.preview.utf8.elementsEqual(rhs.preview.utf8) && lhs.imageKey == rhs.imageKey
    }

    init(entryId: Int64, language: Language, headword: String, preview: String, imageKey: String? = nil) {
        self.entryId = entryId
        self.language = language
        self.headword = headword
        self.preview = preview
        self.imageKey = imageKey
    }
}

/// Full stored row preimage, not just an integer ID or current dictionary text.
struct StudyProgressEvidence: Equatable {
    let entryID: Int64
    let lang: Data
    let headword: Data
    let preview: Data
    let state: String
    let numbers: [Int]
    let realNumbers: [Double]
    let nextReviewAt: Date
    let lastReviewedAt: Date?
    let known: Bool
    let suspended: Bool

    init(_ row: FlashcardProgress) {
        entryID = row.entryId
        lang = Data(row.lang.utf8)
        headword = Data(row.headword.utf8)
        preview = Data(row.preview.utf8)
        state = row.vocabState
        numbers = [row.repetitions, row.intervalDays, row.masteryStage, row.lapses,
                   row.recognitionReps, row.productionReps, row.contextReps, row.listeningReps,
                   row.formReps, row.collocationReps, row.calibratedGuesses, row.overconfidentErrors]
        realNumbers = [row.easeFactor, row.stabilityDays, row.difficulty]
        nextReviewAt = row.nextReviewAt
        lastReviewedAt = row.lastReviewedAt
        known = row.isKnownSkipped
        suspended = row.isSuspended
    }

    func matches(_ card: StudyCard, now: Date) -> Bool {
        entryID == card.entryId && lang == Data(card.language.rawValue.utf8) &&
            headword == Data(card.headword.utf8) && preview == Data(card.preview.utf8) &&
            !known && !suspended && state != VocabState.known.rawValue &&
            state != VocabState.suspended.rawValue && VocabState(rawValue: state) != nil &&
            numbers.allSatisfy { $0 >= 0 && $0 < Int.max / 4 } && (0...4).contains(numbers[2]) &&
            realNumbers.allSatisfy { $0.isFinite && $0 >= 0 } &&
            nextReviewAt.timeIntervalSinceReferenceDate.isFinite &&
            (lastReviewedAt.map { $0.timeIntervalSinceReferenceDate.isFinite && $0 <= now } ?? true)
    }
}

struct StudyStoredProgress: Equatable {
    let rowID: PersistentIdentifier
    let evidence: StudyProgressEvidence
    init(_ row: FlashcardProgress) {
        rowID = row.persistentModelID
        evidence = StudyProgressEvidence(row)
    }
}

struct StudyStoredFavorite: Equatable {
    let rowID: PersistentIdentifier
    let entryID: Int64
    let lang: Data
    let headword: Data
    let preview: Data
    let addedAt: Date

    init(_ row: FavoriteItem) {
        rowID = row.persistentModelID
        entryID = row.entryId
        lang = Data(row.lang.utf8)
        headword = Data(row.headword.utf8)
        preview = Data(row.preview.utf8)
        addedAt = row.addedAt
    }

    func matches(_ card: StudyCard) -> Bool {
        entryID == card.entryId && lang == Data(card.language.rawValue.utf8) &&
            headword == Data(card.headword.utf8) && preview == Data(card.preview.utf8) &&
            addedAt.timeIntervalSinceReferenceDate.isFinite
    }
}

struct StudyOwnedDeckCard: Equatable {
    let card: StudyCard
    let preimage: StudyStoredProgress?
    let favorite: StudyStoredFavorite?

    init(card: StudyCard, preimage: StudyStoredProgress?, favorite: StudyStoredFavorite? = nil) {
        self.card = card
        self.preimage = preimage
        self.favorite = favorite
    }
}

struct StudyReviewToken: Equatable {
    let visit: UUID
    let generation: UUID
    let index: Int
    let card: StudyCard
    var actionRevision: UUID? = nil

    func matches(visit: UUID?, generation: UUID, index: Int, card: StudyCard?, actionRevision: UUID? = nil) -> Bool {
        self.visit == visit && self.generation == generation && self.index == index &&
            self.card == card && self.actionRevision == actionRevision
    }
}

/// Local-only continuation is a one-way decision for this exact mounted
/// round. No storage retry, recovered grade or success is inferred.
struct StudyClassicRecoveryScope: Equatable {
    let origin: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let visit: UUID
    let generation: UUID
}

struct StudyClassicRecoveryReceipt: Equatable {
    enum Failure: Equatable { case beforeGrade, notAttempted, unconfirmed }
    let scope: StudyClassicRecoveryScope
    let token: StudyReviewToken
    let failure: Failure
    var skipsAttemptedCard: Bool { failure != .beforeGrade }
}

struct StudyClassicRecoveryState {
    private enum Phase {
        case recording
        case offered(StudyClassicRecoveryReceipt)
        case practiceOnly(StudyClassicRecoveryScope)
        case retired
    }
    private var phase = Phase.recording

    var allowsRecording: Bool {
        if case .recording = phase { return true }
        return false
    }
    var isPracticeOnly: Bool {
        if case .practiceOnly = phase { return true }
        return false
    }
    var offered: StudyClassicRecoveryReceipt? {
        if case .offered(let receipt) = phase { return receipt }
        return nil
    }

    func admitsPracticeOnly(current: StudyClassicRecoveryScope?) -> Bool {
        if case .practiceOnly(let scope) = phase { return scope == current }
        return false
    }

    mutating func offer(_ receipt: StudyClassicRecoveryReceipt, current: StudyClassicRecoveryScope?,
                         token: StudyReviewToken?) -> Bool {
        guard allowsRecording, receipt.skipsAttemptedCard, receipt.scope == current, receipt.token == token,
              receipt.token.visit == receipt.scope.visit, receipt.token.generation == receipt.scope.generation else { return false }
        phase = .offered(receipt)
        return true
    }

    mutating func accept(_ receipt: StudyClassicRecoveryReceipt, current: StudyClassicRecoveryScope?,
                          token: StudyReviewToken?) -> Bool {
        guard offered == receipt, receipt.scope == current, receipt.token == token else { return false }
        phase = .practiceOnly(receipt.scope)
        return true
    }

    /// A tap on an earlier rendered card may observe newly unavailable
    /// write permission before SwiftUI refreshes the visible recovery panel.
    mutating func offerBeforeGrade(_ receipt: StudyClassicRecoveryReceipt, current: StudyClassicRecoveryScope?,
                                    token: StudyReviewToken?) -> Bool {
        guard allowsRecording, !receipt.skipsAttemptedCard, receipt.scope == current, receipt.token == token,
              receipt.token.visit == receipt.scope.visit, receipt.token.generation == receipt.scope.generation else { return false }
        phase = .offered(receipt)
        return true
    }

    /// Exact pre-rating write unavailability is an independent opt-in:
    /// there is no prior grade to skip, credit or retry.
    mutating func acceptBeforeGrade(_ receipt: StudyClassicRecoveryReceipt, current: StudyClassicRecoveryScope?,
                                     token: StudyReviewToken?) -> Bool {
        guard allowsRecording, !receipt.skipsAttemptedCard, receipt.scope == current, receipt.token == token,
              receipt.token.visit == receipt.scope.visit, receipt.token.generation == receipt.scope.generation else { return false }
        phase = .practiceOnly(receipt.scope)
        return true
    }

    mutating func retire() {
        if !allowsRecording { phase = .retired }
    }

    mutating func block() { phase = .retired }
}

private struct StudyDayEvidence: Equatable {
    let key: String
    let numbers: [Int]
    init(_ row: DailyStudyLog) {
        key = row.dateKey
        numbers = [row.wordsReviewed, row.wordsLearned, row.xpEarned, row.roundsCompleted,
                   row.studySeconds, row.correctReviews]
    }
}

/// Classic recognition scheduling, not a numeric lookup or ambient-context write.
/// Every eligible action stages one exact row and one daily log in an isolated
/// writer. A separate fresh context confirms both after the throwing save.
@MainActor
enum StudyClassicOwnedWriter {
    static func commit(_ item: StudyOwnedDeckCard, proof: QualifiedFavoriteSnapshotProof,
                       rating: ReviewRating, responseMs: Int64,
                       now: Date, container: ModelContainer, authorize: () -> Bool,
                       beforeSave: () throws -> Void = {}) throws {
        let card = item.card
        guard proof.identity.entryID == card.entryId, card.language == proof.mode.base,
              proof.previewTarget == proof.mode.translationTarget(for: card.language).rawValue,
              proof.lang.utf8.elementsEqual(card.language.rawValue.utf8),
              proof.headword.utf8.elementsEqual(card.headword.utf8),
              proof.preview.utf8.elementsEqual(card.preview.utf8),
              FavoriteEntryFingerprint.isValidID(card.entryId),
              QualifiedFavoriteSnapshotFields.validRequiredText(card.headword),
              QualifiedFavoriteSnapshotFields.validRequiredText(card.preview),
              responseMs >= 0, now.timeIntervalSinceReferenceDate.isFinite else {
            throw WordGameOwnedWriteError.notAttempted
        }
        let key = WordGameEngine.dateKey(for: now)
        let id = card.entryId
        var cardQuery = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        cardQuery.fetchLimit = 2
        var dayQuery = FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key })
        dayQuery.fetchLimit = 2
        var favoriteQuery = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == id })
        favoriteQuery.fetchLimit = 2

        let expected = try WordGameOwnedWriter.transaction(
            container: container, authorize: authorize, beforeSave: beforeSave
        ) { context -> (StudyProgressEvidence, StudyDayEvidence) in
            let rows = try context.fetch(cardQuery)
            guard rows.count <= 1, rows.first.map(StudyStoredProgress.init) == item.preimage,
                  item.preimage?.evidence.matches(card, now: now) ?? true else {
                throw WordGameOwnedWriteError.notAttempted
            }
            // Even a fresh practice row cannot adopt a legacy ID with a
            // conflicting or changed historical favorite. Never update it.
            let favorites = try context.fetch(favoriteQuery)
            guard favorites.count <= 1, favorites.first.map(StudyStoredFavorite.init) == item.favorite,
                  item.favorite?.matches(card) ?? true else { throw WordGameOwnedWriteError.notAttempted }
            let existing = rows.first
            let daily = try context.fetch(dayQuery)
            guard daily.count <= 1 else { throw WordGameOwnedWriteError.notAttempted }
            let currentFsrs = existing.map {
                FsrsState(stabilityDays: $0.stabilityDays, difficulty: $0.difficulty,
                    reps: $0.repetitions, lapses: $0.lapses,
                    vocabState: VocabState(rawValue: $0.vocabState) ?? .learning,
                    recognitionReps: $0.recognitionReps, productionReps: $0.productionReps,
                    contextReps: $0.contextReps, listeningReps: $0.listeningReps,
                    formReps: $0.formReps, collocationReps: $0.collocationReps,
                    calibratedGuesses: $0.calibratedGuesses, overconfidentErrors: $0.overconfidentErrors)
            } ?? FsrsState()
            let fsrsRating: FsrsRating = switch rating {
            case .again: .again
            case .good: .good
            case .easy: .easy
            }
            let elapsedDays = existing?.lastReviewedAt.map {
                max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds)
            } ?? 0.0
            let result = FsrsScheduler.review(current: currentFsrs, rating: fsrsRating,
                elapsedDays: elapsedDays, now: now, context: ReviewContext(skill: .recognition))
            let eval = WordGameEngine.evaluateClassicFlashcard(existing: existing?.snapshot,
                entryId: id, rating: rating, intervalDays: max(1, result.intervalDays),
                nextDue: result.nextReviewAt, now: now)
            let row = existing ?? FlashcardProgress(entryId: id, lang: card.language.rawValue,
                                                     headword: card.headword, preview: card.preview)
            if existing == nil { context.insert(row) }
            row.repetitions = result.state.reps
            row.intervalDays = max(1, result.intervalDays)
            row.nextReviewAt = result.nextReviewAt
            row.masteryStage = eval.updated.masteryStage
            row.stabilityDays = result.state.stabilityDays
            row.lapses = result.state.lapses
            row.lastReviewedAt = now
            row.isKnownSkipped = false
            row.difficulty = result.state.difficulty
            row.vocabState = result.state.vocabState.rawValue
            row.recognitionReps = result.state.recognitionReps
            row.productionReps = result.state.productionReps
            row.contextReps = result.state.contextReps
            row.listeningReps = result.state.listeningReps
            row.formReps = result.state.formReps
            row.collocationReps = result.state.collocationReps
            row.calibratedGuesses = result.state.calibratedGuesses
            row.overconfidentErrors = result.state.overconfidentErrors
            // Keep the stored raw text, ease and flags not changed by this
            // classic scheduler. A failed first review is not learned.
            let today = daily.first ?? DailyStudyLog(dateKey: key)
            if daily.isEmpty { context.insert(today) }
            let old = StudyDayEvidence(today)
            guard old.numbers.allSatisfy({ $0 >= 0 && $0 < Int.max - 120 }),
                  eval.xpAwarded >= 0 && eval.xpAwarded <= 120 else {
                throw WordGameOwnedWriteError.notAttempted
            }
            today.wordsReviewed += 1
            if eval.newlyLearned && eval.isCorrect { today.wordsLearned += 1 }
            today.xpEarned += eval.xpAwarded
            today.studySeconds += Int(min(60, max(1, responseMs / 1000 + (responseMs % 1000 >= 500 ? 1 : 0))))
            if eval.isCorrect { today.correctReviews += 1 }
            let progress = StudyProgressEvidence(row)
            guard progress.realNumbers.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  progress.nextReviewAt.timeIntervalSinceReferenceDate.isFinite else {
                throw WordGameOwnedWriteError.notAttempted
            }
            return (progress, StudyDayEvidence(today))
        }
        // A thrown or mismatched post-save readback is an unconfirmed commit,
        // never permission to replay a grade or show XP.
        guard authorize() else { throw WordGameOwnedWriteError.saveUnconfirmed }
        let read = ModelContext(container)
        read.autosaveEnabled = false
        do {
            let rows = try read.fetch(cardQuery), days = try read.fetch(dayQuery)
            let favorites = try read.fetch(favoriteQuery)
            guard rows.count == 1, days.count == 1, favorites.count <= 1,
                  favorites.first.map(StudyStoredFavorite.init) == item.favorite,
                  StudyProgressEvidence(rows[0]) == expected.0,
                  StudyDayEvidence(days[0]) == expected.1,
                  item.preimage.map({ $0.rowID == rows[0].persistentModelID }) ?? true,
                  !read.hasChanges, authorize() else { throw WordGameOwnedWriteError.saveUnconfirmed }
        } catch { throw WordGameOwnedWriteError.saveUnconfirmed }
    }
}

/// A mounted classic-study route must prove its exact registered learner, not
/// merely match a fallback profile returned by the display registry.
struct StudyClassicMountAdmission {
    static func admits(_ owner: WordGameMountedOwner, mountedProfileID: String,
                       activeProfileID: String, registryAdmitted: Bool) -> Bool {
        registryAdmitted && mountedProfileID.utf8.elementsEqual(owner.profileID.utf8) &&
            activeProfileID.utf8.elementsEqual(owner.profileID.utf8)
    }

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        origin: SavedWordProfileOrigin?) -> WordGameLaunchOrigin? {
        guard let origin,
              let captured = WordGameLaunchOrigin.capture(settings: settings, context: context, origin: origin),
              admits(captured.owner, mountedProfileID: origin.profileID,
                     activeProfileID: settings.activeProfileId,
                     registryAdmitted: settings.admitsMountedProfileAuthority(captured.owner)) else { return nil }
        return captured
    }
}

/// Immutable authority of the rendered Classic Flashcards control. Parent
/// visibility is required at dispatch, not after its normal navigation push.
struct StudyClassicLaunchReceipt: Identifiable, Hashable {
    let id = UUID()
    let origin: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier
    let parentVisit: UUID
    let sourceRevision: UUID
    let source: GameDeckSource

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    var initialTopic: String? {
        if case .topic(let name) = source { return name }
        return nil
    }

    static func sameSource(_ lhs: GameDeckSource, _ rhs: GameDeckSource) -> Bool {
        switch (lhs, rhs) {
        case (.topic(let a), .topic(let b)):
            return a.utf8.elementsEqual(b.utf8)
        case (.examPack(let aTag, let aLabel), .examPack(let bTag, let bLabel)):
            return aTag.utf8.elementsEqual(bTag.utf8) && aLabel.utf8.elementsEqual(bLabel.utf8)
        default: return lhs == rhs
        }
    }

    func matchesMount(origin observed: WordGameLaunchOrigin?, repositoryID observedRepository: ObjectIdentifier?) -> Bool {
        guard let observed, observed == origin else { return false }
        return observed.owner.profileID.utf8.elementsEqual(origin.owner.profileID.utf8) &&
            observedRepository == repositoryID
    }

    func admitsTap(parentVisit observedVisit: UUID?, sourceRevision observedRevision: UUID,
                   source observedSource: GameDeckSource, origin observed: WordGameLaunchOrigin?,
                   repositoryID observedRepository: ObjectIdentifier?, foreground: Bool,
                   optionsVisible: Bool, otherPresentation: Bool) -> Bool {
        foreground && optionsVisible && !otherPresentation && observedVisit == parentVisit &&
            observedRevision == sourceRevision && Self.sameSource(source, observedSource) &&
            matchesMount(origin: observed, repositoryID: observedRepository)
    }

    func admitsInitialMount(pending: Self?, mountedID: UUID?, sourceRevision observedRevision: UUID,
                            source observedSource: GameDeckSource, origin observed: WordGameLaunchOrigin?,
                            repositoryID observedRepository: ObjectIdentifier?, foreground: Bool,
                            optionsVisible: Bool, otherPresentation: Bool) -> Bool {
        pending?.id == id && mountedID == nil && foreground && optionsVisible && !otherPresentation &&
            observedRevision == sourceRevision && Self.sameSource(source, observedSource) &&
            matchesMount(origin: observed, repositoryID: observedRepository)
    }
}

/// Topic metadata is a separate read-only request from card loading. Its
/// receipt prevents a stale mode, repository, visit or retry from publishing
/// or offering a topic to a replacement practice round.
struct StudyClassicTopicRequest: Equatable {
    let revision: UUID
    let visit: UUID
    let origin: WordGameLaunchOrigin
    let repositoryID: ObjectIdentifier

    func matches(revision observedRevision: UUID, visit observedVisit: UUID?,
                 origin observedOrigin: WordGameLaunchOrigin?, repositoryID observedRepository: ObjectIdentifier?) -> Bool {
        guard let observedOrigin, observedOrigin == origin else { return false }
        return revision == observedRevision && visit == observedVisit &&
            observedOrigin.owner.profileID.utf8.elementsEqual(origin.owner.profileID.utf8) &&
            repositoryID == observedRepository
    }
}

enum StudyClassicTopicResult: Equatable {
    case loaded(StudyClassicTopicRequest, [TopicCount])
    case failed(StudyClassicTopicRequest)

    static func validated(_ request: StudyClassicTopicRequest, rows: [TopicCount]) -> Self {
        var ids = Set<String>()
        guard rows.allSatisfy({ row in
            !row.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                row.count > 0 && ids.insert(row.topic).inserted
        }) else { return .failed(request) }
        return .loaded(request, rows)
    }

    var request: StudyClassicTopicRequest {
        switch self {
        case .loaded(let request, _), .failed(let request): return request
        }
    }

    func offers(_ topic: String) -> Bool {
        guard case .loaded(_, let topics) = self else { return false }
        return topics.contains { $0.topic.utf8.elementsEqual(topic.utf8) }
    }
}

private enum StudyDeck: Hashable {
    case frequency
    case illustrated
    case saved
    case topic(String)
}

@MainActor
struct StudyView: View {
    @ScaledMetric(relativeTo: .title) private var textSize34: CGFloat = 34
    let launchReceipt: StudyClassicLaunchReceipt
    let admitInitialMount: () -> Bool

    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(SettingsStore.self) private var settings

    @Environment(\.savedWordProfileOrigin) private var mountedOrigin
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var selectedDeck: StudyDeck
    @State private var topicRevision = UUID()
    @State private var topicResult: StudyClassicTopicResult?
    @State private var cards: [StudyOwnedDeckCard] = []
    @State private var currentIndex = 0
    @State private var flipped = false
    @State private var reviewedCount = 0
    @State private var cardPresentedAt: Date = .now
    @State private var dragOffset: CGFloat = 0
    @State private var isFlyingOut = false
    @State private var originalOwner: WordGameMountedOwner?
    @State private var capturedInitialOwner = false
    @State private var visible = false
    @State private var visit: UUID?
    @State private var generation = UUID()
    @State private var actionRevision = UUID()
    @State private var loadedOrigin: WordGameLaunchOrigin?
    @State private var loadedRepository: ObjectIdentifier?
    @State private var loading = true
    @State private var unavailable = false
    @State private var writeUnconfirmed = false
    @State private var recovery = StudyClassicRecoveryState()
    @State private var pendingGrade: StudyReviewToken?

    /// Horizontal distance after which releasing the card counts as a swipe.
    private let swipeThreshold: CGFloat = 110

    init(launchReceipt: StudyClassicLaunchReceipt, admitInitialMount: @escaping () -> Bool) {
        self.launchReceipt = launchReceipt
        self.admitInitialMount = admitInitialMount
        _selectedDeck = State(initialValue: launchReceipt.initialTopic.map { .topic($0) } ?? .frequency)
    }

    private var selectedTopicName: String? {
        if case .topic(let name) = selectedDeck { return name }
        return nil
    }

    var body: some View {
        let renderedGeneration = generation
        let renderedVisit = visit
        let renderedTopicRevision = topicRevision
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    deckPill(title: AppLanguage.localized( "Most Common"), active: selectedDeck == .frequency) {
                        selectDeck(.frequency, generation: renderedGeneration, visit: renderedVisit)
                    }
                    if !WordImageCatalog.shared.dailyPool.isEmpty {
                        deckPill(title: AppLanguage.localized( "Picture Cards"), active: selectedDeck == .illustrated) {
                            selectDeck(.illustrated, generation: renderedGeneration, visit: renderedVisit)
                        }
                    }
                    // Saved classic practice remains held until a qualified
                    // saved-word writer exists. Do not offer a dead-end button.
                    Label(AppLanguage.localized("Saved-word practice unavailable"), systemImage: "lock")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .accessibilityElement(children: .combine)
                    if let result = currentTopicResult() {
                        switch result {
                        case .loaded(let request, let topics):
                            ForEach(topics) { item in
                                deckPill(title: TopicLocalization.displayName(for: item.topic), active: selectedDeck == .topic(item.topic)) {
                                    selectTopic(item.topic, request: request, generation: renderedGeneration, visit: renderedVisit)
                                }
                            }
                        case .failed(let request):
                            VStack(alignment: .leading, spacing: 4) {
                                Text(AppLanguage.localized("Could not load practice topics."))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.textSecondary)
                                Button(AppLanguage.localized("Retry")) { retryTopics(request) }
                                    .buttonStyle(.adaptiveBordered)
                            }
                        }
                    } else if acceptingCurrentMount() != nil {
                        ProgressView()
                            .accessibilityLabel(AppLanguage.localized("Topics"))
                    }
                }
                .padding(.horizontal)
            }
            .padding(.top, 8)

            if let receipt = recovery.offered {
                ContentUnavailableView {
                    Label(AppLanguage.localized(receipt.failure == .beforeGrade
                        ? "Practice only — progress not saved" : (receipt.failure == .unconfirmed
                        ? "Could not confirm saved practice" : "Could not save this practice")), systemImage: "exclamationmark.circle")
                } description: {
                    Text(AppLanguage.localized("Earlier confirmed progress is kept. No further progress or rewards are recorded."))
                } actions: {
                    if receipt.scope == currentRecoveryScope(), receipt.token == currentRenderedToken {
                        Button(AppLanguage.localized("Continue without saving")) { acceptRecovery(receipt) }
                            .buttonStyle(.adaptiveBorderedProminent)
                    }
                }
            } else if let receipt = beforeGradeRecoveryReceipt {
                ContentUnavailableView {
                    Label(AppLanguage.localized("Practice only — progress not saved"), systemImage: "exclamationmark.circle")
                } description: {
                    Text(AppLanguage.localized("Earlier confirmed progress is kept. No further progress or rewards are recorded."))
                } actions: {
                    Button(AppLanguage.localized("Continue without saving")) { acceptBeforeGradeRecovery(receipt) }
                        .buttonStyle(.adaptiveBorderedProminent)
                }
            } else if (!recovery.allowsRecording || writeUnconfirmed) && !localRecoveryCurrent {
                ContentUnavailableView(AppLanguage.localized("Close this screen and try again."),
                                       systemImage: "exclamationmark.circle")
            } else if loading && acceptingCurrentMount() != nil {
                ProgressView()
            } else if unavailable || (!localRecoveryCurrent && !loadedCurrent()) {
                ContentUnavailableView {
                    Label(AppLanguage.localized("Could not load this practice round"), systemImage: "exclamationmark.circle")
                } actions: {
                    if acceptingCurrentMount() != nil && selectedDeck != .saved {
                        Button(AppLanguage.localized("Study Again")) { requestReload(renderedGeneration, renderedVisit) }
                            .buttonStyle(.adaptiveBordered)
                    }
                }
            } else if cards.isEmpty {
                ContentUnavailableView(
                    AppLanguage.localized( "Nothing to study yet"),
                    systemImage: "graduationcap",
                    description: Text(AppLanguage.localized( "Save a few words with the star icon or pick a topic above."))
                )
            } else if currentIndex >= cards.count {
                ContentUnavailableView {
                    Label(AppLanguage.localized( "Session complete!"), systemImage: "checkmark.circle.fill")
                } description: {
                    if localRecoveryCurrent {
                        VStack(spacing: 4) {
                            Text(AppLanguage.localized("Practice only — progress not saved"))
                            Text(AppLanguage.localized("Earlier confirmed progress is kept. No further progress or rewards are recorded."))
                        }
                    } else {
                        Text(AppLanguage.localized("You reviewed \(reviewedCount) cards."))
                    }
                } actions: {
                    if localRecoveryCurrent {
                        Button(AppLanguage.localized("Done")) {
                            guard localRecoveryCurrent else { return }
                            dismiss()
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    } else {
                        Button(AppLanguage.localized( "Study Again")) {
                            requestReload(renderedGeneration, renderedVisit)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                }
            } else {
                let card = cards[currentIndex].card
                let token = StudyReviewToken(visit: visit ?? UUID(), generation: generation,
                                             index: currentIndex, card: card, actionRevision: actionRevision)
                if localRecoveryCurrent {
                    Text(AppLanguage.localized("Practice only — progress not saved"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                }
                ProgressView(value: Double(currentIndex), total: Double(cards.count))
                    .padding(.horizontal)

                Text("\(currentIndex + 1) / \(cards.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                VStack(spacing: 14) {
                    if let imageKey = card.imageKey, selectedDeck == .illustrated || flipped {
                        WordIllustrationView(
                            imageKey: imageKey,
                            size: selectedDeck == .illustrated ? 148 : 120,
                            cornerRadius: 18
                        )
                    }
                    LanguageTag(language: card.language)
                    Text(card.headword)
                        .font(.system(size: textSize34 * settings.fontScale.multiplier, weight: .bold))
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(AppTheme.textPrimary)
                        .multilineTextAlignment(.center)
                    if card.language == .tajik {
                        let latin = TajikTransliterator.toLatin(card.headword)
                        if !latin.isEmpty {
                            Text("/\(latin)/")
                                .font(.headline.italic())
                                .foregroundStyle(AppTheme.accent)
                        }
                    }
                    if flipped {
                        Text(card.preview.isEmpty ? "—" : card.preview)
                            .font(.title3)
                            .foregroundStyle(AppTheme.accent)
                            .multilineTextAlignment(.center)
                    } else {
                        Text(AppLanguage.localized( "Tap card to reveal translation"))
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .background(AppTheme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(AppTheme.border.opacity(0.7), lineWidth: 1)
                )
                .overlay(alignment: .top) { swipeHint }
                .padding(.horizontal)
                .offset(x: dragOffset)
                .rotationEffect(.degrees(Double(dragOffset) / 25), anchor: .bottom)
                .id("\(token.generation)-\(token.index)")
                .onTapGesture {
                    guard current(token), pendingGrade == nil else {
                        offerBeforeGradeFromStaleAction(token)
                        return
                    }
                    flipped.toggle()
                }
                // Works on every card, the last one included: swiping it opens "Session complete".
                .gesture(
                    DragGesture(minimumDistance: 15)
                        .onChanged { value in
                            guard current(token), pendingGrade == nil else { return }
                            dragOffset = value.translation.width
                        }
                        .onEnded { value in
                            guard current(token), pendingGrade == nil else {
                                offerBeforeGradeFromStaleAction(token)
                                return
                            }
                            let width = value.predictedEndTranslation.width
                            if abs(width) > swipeThreshold {
                                swipe(token, right: width > 0)
                            } else {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { dragOffset = 0 }
                            }
                        }
                )
                .accessibilityAction(named: Text(AppLanguage.localized( "Good"))) { startGrade(token, .good) }
                .accessibilityAction(named: Text(AppLanguage.localized( "Again"))) { startGrade(token, .again) }

                Text(AppLanguage.localized( "Swipe right if you know it, left to repeat"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)

                Spacer()

                if !flipped {
                    Button {
                        guard current(token), pendingGrade == nil else {
                            offerBeforeGradeFromStaleAction(token)
                            return
                        }
                        flipped = true
                    } label: {
                        Text(AppLanguage.localized( "Show Answer"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal)
                } else {
                    HStack(spacing: 10) {
                        Button(role: .destructive) { startGrade(token, .again) } label: {
                            Text(AppLanguage.localized( "Again"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button { startGrade(token, .good) } label: {
                            Text(AppLanguage.localized( "Good"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBordered)

                        Button { startGrade(token, .easy) } label: {
                            Text(AppLanguage.localized( "Easy"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                    }
                    .controlSize(.large)
                    .padding(.horizontal)
                    .disabled(pendingGrade != nil)
                }
            }
        }
        .padding(.bottom, 16)
        .background(AppTheme.background)
        .navigationTitle(selectedTopicName.map { AppLanguage.localized( "Study: \(TopicLocalization.displayName(for: $0))") } ?? AppLanguage.localized( "Flashcards"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                StudyLanguageMenu(
                    title: selectedTopicName.map { AppLanguage.localized( "Study: \(TopicLocalization.displayName(for: $0))") } ?? AppLanguage.localized( "Flashcards")
                )
            }
        }
        .onAppear {
            visible = true
            if !capturedInitialOwner {
                capturedInitialOwner = true
                // The first mount must adopt the handed-off original authority.
                // It must never mint a replacement owner/session from current state.
                if scenePhase == .active, UIApplication.shared.applicationState == .active,
                   let captured = StudyClassicMountAdmission.capture(settings: settings, context: modelContext,
                                                                     origin: mountedOrigin),
                   launchReceipt.matchesMount(origin: captured, repositoryID: repository.map { ObjectIdentifier($0) }),
                   admitInitialMount() {
                    originalOwner = captured.owner
                }
            }
            visit = UUID()
            retireTopicsAndReload()
        }
        .task(id: renderedGeneration) { await reloadCards(renderedGeneration) }
        .task(id: renderedTopicRevision) { await reloadTopics(renderedTopicRevision) }
        .onChange(of: settings.studyMode) { _, _ in
            // A topic chosen in the old language is not a choice for a new one.
            if case .topic = selectedDeck { selectedDeck = .frequency }
            retireTopicsAndReload()
        }
        .onChange(of: repository.map { ObjectIdentifier($0) }) { _, _ in
            if case .topic = selectedDeck { selectedDeck = .frequency }
            retireTopicsAndReload()
        }
        .onChange(of: settings.practiceSessionID) { _, _ in retireTopicsAndReload() }
        .onChange(of: settings.savedWordActivation) { _, _ in retireTopicsAndReload() }
        .onChange(of: settings.activeProfileId) { _, _ in retireTopicsAndReload() }
        .onChange(of: scenePhase) { _, phase in
            visit = phase == .active && visible ? UUID() : nil
            retireTopicsAndReload()
        }
        .onDisappear {
            visible = false
            visit = nil
            retireTopicsAndReload()
        }
    }

    /// "Good" / "Again" stamp that fades in while the card is dragged.
    @ViewBuilder
    private var swipeHint: some View {
        let strength = min(1, abs(dragOffset) / swipeThreshold)
        if dragOffset != 0 {
            let right = dragOffset > 0
            Text(right ? AppLanguage.localized( "Good") : AppLanguage.localized( "Again"))
                .font(.headline.weight(.heavy))
                .textCase(.uppercase)
                .foregroundStyle(right ? AppTheme.accent : Color.red)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(right ? AppTheme.accent : Color.red, lineWidth: 3)
                )
                .rotationEffect(.degrees(right ? -12 : 12))
                .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing)
                .padding(24)
                .opacity(strength)
                .accessibilityHidden(true)
        }
    }

    /// A swipe owns this exact rendered card before any animation delay.
    private func swipe(_ token: StudyReviewToken, right: Bool) {
        guard current(token), pendingGrade == nil else {
            offerBeforeGradeFromStaleAction(token)
            return
        }
        pendingGrade = token
        isFlyingOut = true
        withAnimation(.easeIn(duration: 0.2)) { dragOffset = right ? 700 : -700 }
        Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            guard !Task.isCancelled, pendingGrade == token else { return }
            await grade(token, right ? .good : .again)
        }
    }

    private func startGrade(_ token: StudyReviewToken, _ rating: ReviewRating) {
        guard current(token), pendingGrade == nil else {
            offerBeforeGradeFromStaleAction(token)
            return
        }
        pendingGrade = token
        Task { @MainActor in await grade(token, rating) }
    }

    @ViewBuilder
    private func deckPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(active ? "✓ \(title)" : title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.adaptivePlain)
        .disabled(!recovery.allowsRecording || writeUnconfirmed)
    }

    private func acceptingCurrentMount() -> WordGameLaunchOrigin? {
        guard visible, visit != nil, scenePhase == .active, UIApplication.shared.applicationState == .active,
              recovery.allowsRecording, !writeUnconfirmed, !modelContext.hasChanges, let originalOwner,
              let observed = StudyClassicMountAdmission.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              observed.owner == originalOwner,
              observed.owner.profileID.utf8.elementsEqual(originalOwner.profileID.utf8) else { return nil }
        return observed
    }

    private func loadedCurrent() -> Bool {
        guard let origin = loadedOrigin, let repository, let loadedRepository,
              ObjectIdentifier(repository) == loadedRepository else { return false }
        return acceptingCurrentMount() == origin
    }

    private func currentRecoveryScope() -> StudyClassicRecoveryScope? {
        guard visible, let visit, scenePhase == .active, UIApplication.shared.applicationState == .active,
              let originalOwner, let loadedOrigin, let repository, let loadedRepository,
              ObjectIdentifier(repository) == loadedRepository,
              let observed = StudyClassicMountAdmission.capture(settings: settings, context: modelContext, origin: mountedOrigin),
              observed == loadedOrigin, observed.owner == originalOwner,
              observed.owner.profileID.utf8.elementsEqual(originalOwner.profileID.utf8) else { return nil }
        // Display-only recovery never asks the shared context to save or roll back.
        return .init(origin: observed, repositoryID: loadedRepository, visit: visit, generation: generation)
    }

    private var currentRenderedToken: StudyReviewToken? {
        guard let visit, cards.indices.contains(currentIndex) else { return nil }
        return .init(visit: visit, generation: generation, index: currentIndex,
                     card: cards[currentIndex].card, actionRevision: actionRevision)
    }

    private var localRecoveryCurrent: Bool {
        recovery.admitsPracticeOnly(current: currentRecoveryScope())
    }

    private var beforeGradeRecoveryReceipt: StudyClassicRecoveryReceipt? {
        guard recovery.allowsRecording, !writeUnconfirmed, !loading, !unavailable,
              pendingGrade == nil, modelContext.hasChanges, let scope = currentRecoveryScope(),
              let token = currentRenderedToken else { return nil }
        return .init(scope: scope, token: token, failure: .beforeGrade)
    }

    private func offerBeforeGradeFromStaleAction(_ token: StudyReviewToken) {
        guard let receipt = beforeGradeRecoveryReceipt, receipt.token == token else { return }
        _ = recovery.offerBeforeGrade(receipt, current: currentRecoveryScope(), token: currentRenderedToken)
        dragOffset = 0
    }

    private func acceptBeforeGradeRecovery(_ receipt: StudyClassicRecoveryReceipt) {
        guard beforeGradeRecoveryReceipt == receipt,
              recovery.acceptBeforeGrade(receipt, current: currentRecoveryScope(), token: currentRenderedToken) else { return }
        // Preserve the ungraded current card, its revealed state and every
        // previously acknowledged count. Retire pre-consent input callbacks.
        actionRevision = UUID()
        isFlyingOut = false
        dragOffset = 0
    }

    private func current(_ token: StudyReviewToken) -> Bool {
        !unavailable && !loading && (localRecoveryCurrent || loadedCurrent()) && currentRenderedToken == token
    }

    private func offerRecovery(_ token: StudyReviewToken, failure: StudyClassicRecoveryReceipt.Failure) {
        guard pendingGrade == token else { return }
        if let scope = currentRecoveryScope() {
            let receipt = StudyClassicRecoveryReceipt(scope: scope, token: token, failure: failure)
            if !recovery.offer(receipt, current: scope, token: currentRenderedToken) { recovery.block() }
        } else {
            recovery.block()
        }
        if failure == .unconfirmed { writeUnconfirmed = true }
        pendingGrade = nil
        isFlyingOut = false
        dragOffset = 0
    }

    private func acceptRecovery(_ receipt: StudyClassicRecoveryReceipt) {
        guard pendingGrade == nil,
              recovery.accept(receipt, current: currentRecoveryScope(), token: currentRenderedToken) else { return }
        if receipt.skipsAttemptedCard {
            // The failed/uncertain card was already graded by the learner.
            // Never attempt its write again or count it as saved progress.
            advanceCard(credited: false)
        } else {
            // No grade was dispatched on the prior rendered card. Retire
            // pre-consent callbacks without moving to a different card.
            actionRevision = UUID()
            isFlyingOut = false
            dragOffset = 0
        }
    }

    private func advanceCard(credited: Bool) {
        pendingGrade = nil
        if credited { reviewedCount += 1 }
        currentIndex += 1
        flipped = false
        isFlyingOut = false
        dragOffset = 0
        cardPresentedAt = .now
    }

    private func currentTopicResult() -> StudyClassicTopicResult? {
        guard let topicResult, admitsTopicRequest(topicResult.request) else { return nil }
        return topicResult
    }

    private func admitsTopicRequest(_ request: StudyClassicTopicRequest) -> Bool {
        request.matches(revision: topicRevision, visit: visit, origin: acceptingCurrentMount(),
                        repositoryID: repository.map { ObjectIdentifier($0) })
    }

    private func selectTopic(_ topic: String, request: StudyClassicTopicRequest,
                             generation expected: UUID, visit expectedVisit: UUID?) {
        guard let result = currentTopicResult(), result.request == request, result.offers(topic) else { return }
        selectDeck(.topic(topic), generation: expected, visit: expectedVisit)
    }

    private func retryTopics(_ request: StudyClassicTopicRequest) {
        guard case .failed(let current)? = currentTopicResult(), current == request else { return }
        retireTopics()
    }

    private func retireTopics() {
        topicRevision = UUID()
        topicResult = nil
    }

    private func retireTopicsAndReload() {
        retireTopics()
        beginReload()
    }

    private func reloadTopics(_ revision: UUID) async {
        guard !Task.isCancelled, revision == topicRevision, let visit,
              let origin = acceptingCurrentMount(), let repository else { return }
        let request = StudyClassicTopicRequest(revision: revision, visit: visit, origin: origin,
                                               repositoryID: ObjectIdentifier(repository))
        do {
            let rows = try await repository.topics(mode: request.origin.mode)
            guard !Task.isCancelled, admitsTopicRequest(request) else { return }
            topicResult = StudyClassicTopicResult.validated(request, rows: rows)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, admitsTopicRequest(request) else { return }
            topicResult = .failed(request)
        }
    }

    private func selectDeck(_ deck: StudyDeck, generation expected: UUID, visit expectedVisit: UUID?) {
        guard expected == generation, expectedVisit == visit,
              deck != .saved, deck != selectedDeck, acceptingCurrentMount() != nil else { return }
        selectedDeck = deck
        beginReload()
    }

    private func requestReload(_ expected: UUID, _ expectedVisit: UUID?) {
        guard expected == generation, expectedVisit == visit,
              acceptingCurrentMount() != nil else { return }
        beginReload()
    }

    /// Retire every old card/action before any asynchronous replacement.
    private func beginReload() {
        recovery.retire()
        generation = UUID()
        actionRevision = UUID()
        loadedOrigin = nil
        loadedRepository = nil
        cards = []
        currentIndex = 0
        reviewedCount = 0
        flipped = false
        dragOffset = 0
        isFlyingOut = false
        pendingGrade = nil
        unavailable = false
        loading = true
    }

    private func reloadCards(_ requestedGeneration: UUID) async {
        guard !Task.isCancelled, requestedGeneration == generation,
              let originalVisit = visit, let origin = acceptingCurrentMount(), let repository else { return }
        let deck = selectedDeck
        let repoID = ObjectIdentifier(repository)
        let mode = origin.mode
        let startOffset = settings.hasCompletedPlacement ? max(0, settings.placementBaselineWords) : 0
        func admitsLoad() -> Bool {
            !Task.isCancelled && generation == requestedGeneration && visit == originalVisit &&
                selectedDeck == deck && acceptingCurrentMount() == origin &&
                self.repository.map { ObjectIdentifier($0) } == repoID
        }
        defer { if admitsLoad() { loading = false } }
        // Saved rows in this actual route have only legacy numeric identity.
        // No qualified saved mount/writer was supplied. Hold rather than remap.
        if deck == .saved { unavailable = true; return }

        let candidates: [WordCardCandidate]
        do {
            switch deck {
            case .frequency:
                candidates = try await repository.learningCandidates(topic: nil, mode: mode,
                    startOffset: startOffset, limit: 100)
            case .illustrated:
                candidates = try await repository.illustratedCandidates(mode: mode, limit: 450)
            case .topic(let topic):
                candidates = try await repository.learningCandidates(topic: topic, mode: mode, limit: 200)
            case .saved:
                return
            }
        } catch {
            if admitsLoad() { unavailable = true }
            return
        }
        guard admitsLoad() else { return }
        // Bound the complete candidate response before allocating candidate indices.
        let maximum: Int = switch deck {
        case .frequency: 100
        case .illustrated: 450
        case .topic: 200
        case .saved: 0
        }
        guard candidates.count <= maximum else {
            unavailable = true
            return
        }
        // Only unambiguous direct current-language candidates are eligible.
        let counts = Dictionary(grouping: candidates, by: \.entryId)
        let vetted: [StudyCard] = candidates.compactMap { candidate in
            guard counts[candidate.entryId]?.count == 1, candidate.language == mode.base,
                  FavoriteEntryFingerprint.isValidID(candidate.entryId),
                  QualifiedFavoriteSnapshotFields.validRequiredText(candidate.headword),
                  QualifiedFavoriteSnapshotFields.validRequiredText(candidate.preview) else { return nil }
            let image = WordImageCatalog.shared.imageKey(for: candidate.language, headword: candidate.headword)
            if deck == .illustrated && image == nil { return nil }
            return StudyCard(entryId: candidate.entryId, language: candidate.language,
                headword: candidate.headword, preview: candidate.preview, imageKey: image)
        }
        // The dictionary fetch suspended; recheck the exact visit before reading
        // only the now-known candidate IDs. A partial/ambiguous read is not absence.
        guard admitsLoad() else { return }
        guard let stored = try? StudyClassicCandidateStorage.read(
            container: modelContext.container, candidateIDs: vetted.map(\.entryId)), admitsLoad() else {
            if admitsLoad() { unavailable = true }
            return
        }
        let now = Date.now
        let raw: [StudyOwnedDeckCard] = vetted.compactMap { card in
            guard let rows = stored.rows(for: card.entryId) else { return nil }
            let preimage = rows.progress
            let favorite = rows.favorite
            // Existing legacy stores can only be reviewed as their exact
            // frozen visible row; any conflicting favorite also blocks the ID.
            guard preimage?.evidence.matches(card, now: now) ?? true,
                  favorite?.matches(card) ?? true else { return nil }
            return .init(card: card, preimage: preimage, favorite: favorite)
        }
        let indexed = Array(raw.enumerated())
        let due = indexed.filter { _, item in
            (item.preimage?.evidence.nextReviewAt ?? .distantPast) <= now
        }
        // Free study may repeat a future card; known/suspended remain excluded.
        let chosen = due.isEmpty ? indexed : due
        guard admitsLoad() else { return }
        cards = chosen.sorted { lhs, rhs in
            let dl = lhs.element.preimage?.evidence.nextReviewAt ?? .distantPast
            let dr = rhs.element.preimage?.evidence.nextReviewAt ?? .distantPast
            return dl == dr ? lhs.offset < rhs.offset : dl < dr
        }.map(\.element)
        loadedOrigin = origin
        loadedRepository = repoID
        cardPresentedAt = .now
    }

    private func grade(_ token: StudyReviewToken, _ rating: ReviewRating) async {
        guard !Task.isCancelled, pendingGrade == token else { return }
        guard current(token) else {
            // A dirty shared context can retire write permission without
            // retiring the exact mounted display; only offer no-write recovery.
            if recovery.allowsRecording, currentRecoveryScope() != nil, currentRenderedToken == token {
                offerRecovery(token, failure: .notAttempted)
            }
            return
        }
        if localRecoveryCurrent {
            // Display-only rating: no dictionary proof, writer, XP or log update.
            advanceCard(credited: false)
            return
        }
        guard recovery.allowsRecording, let repository, let origin = loadedOrigin else { return }
        let item = cards[token.index]
        let card = item.card
        let container = modelContext.container
        let now = Date.now
        let elapsed = now.timeIntervalSince(cardPresentedAt)
        let responseMs = Int64(min(60_000, max(0, elapsed.isFinite ? elapsed * 1000 : 0)))
        // Verify immutable current package/row and the exact rendered canonical
        // preview before touching learning data; never remap a saved ID.
        let proof = try? await repository.qualifiedFavoriteSnapshot(
            entryID: card.entryId, mode: origin.mode,
            previewTarget: origin.mode.translationTarget(for: card.language),
            displayedLang: card.language.rawValue, displayedHeadword: card.headword,
            displayedPreview: card.preview)
        guard !Task.isCancelled, pendingGrade == token else { return }
        guard current(token) else {
            if recovery.allowsRecording, currentRecoveryScope() != nil, currentRenderedToken == token {
                offerRecovery(token, failure: .notAttempted)
            }
            return
        }
        guard let proof, proof.identity.entryID == card.entryId, proof.mode == origin.mode,
              proof.lang.utf8.elementsEqual(card.language.rawValue.utf8),
              proof.headword.utf8.elementsEqual(card.headword.utf8),
              proof.preview.utf8.elementsEqual(card.preview.utf8) else {
            offerRecovery(token, failure: .notAttempted)
            return
        }
        func authorize() -> Bool {
            !Task.isCancelled && recovery.allowsRecording && pendingGrade == token && current(token) &&
                ObjectIdentifier(modelContext.container) == ObjectIdentifier(container)
        }
        do {
            try StudyClassicOwnedWriter.commit(item, proof: proof, rating: rating, responseMs: responseMs,
                now: now, container: container, authorize: authorize)
        } catch WordGameOwnedWriteError.saveUnconfirmed {
            offerRecovery(token, failure: .unconfirmed)
            return
        } catch {
            offerRecovery(token, failure: .notAttempted)
            return
        }
        guard authorize() else {
            // A durable commit may have succeeded but presentation is stale.
            // Never replay or advance a replacement visit.
            if pendingGrade == token {
                writeUnconfirmed = true
                recovery.block()
                pendingGrade = nil
            }
            return
        }
        advanceCard(credited: true)
    }
}
