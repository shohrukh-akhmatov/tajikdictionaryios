import SwiftData
import SwiftUI
import OSLog
import UIKit

/// A word/phrase answer may remain editable at any length, but no oversized
/// pasted draft enters grading, hint processing or a duplicated text projection.
struct WordGameTypingAdmission {
    static let maximumUTF8Bytes = 4_000
    private static let detailedDiffUTF8Bytes = 256

    static func fits(_ text: String) -> Bool {
        text.utf8.prefix(maximumUTF8Bytes + 1).count <= maximumUTF8Bytes
    }

    static func submittedText(_ text: String) -> String? {
        guard fits(text) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func clozeEcho(_ text: String) -> String {
        fits(text) && !text.isEmpty ? text : "_____"
    }

    static func shouldRenderDetailedDiff(_ typed: String, correct: String) -> Bool {
        typed.utf8.prefix(detailedDiffUTF8Bytes + 1).count <= detailedDiffUTF8Bytes &&
            correct.utf8.prefix(detailedDiffUTF8Bytes + 1).count <= detailedDiffUTF8Bytes
    }
}

/// A round with no attempted answers has no measured accuracy.
enum WordGameRoundAccuracy {
    static func percent(firstTryCorrectCount: Int, totalAttempts: Int) -> Int? {
        guard totalAttempts > 0 else { return nil }
        return Int((Double(firstTryCorrectCount) / Double(totalAttempts) * 100).rounded())
    }
}

enum GameDeckSource: Hashable {
    case smartMix
    case dueReviews
    case weakWords
    case saved
    case topic(String)
    case examPack(tag: String, label: String)

    var title: String {
        switch self {
        case .examPack(_, let label): return label
        case .smartMix: return AppLanguage.localized( "Smart Mix")
        case .dueReviews: return AppLanguage.localized( "Due Reviews")
        case .weakWords: return AppLanguage.localized( "Weak Words")
        case .saved: return AppLanguage.localized( "Saved")
        case .topic(let topic): return TopicLocalization.displayName(for: topic)
        }
    }
}

private enum CardPhase: Equatable {
    case answering
    case revealed
    case confirmed(word: String, xp: Int, wasSpellingPractice: Bool)

    var isFinished: Bool {
        if case .confirmed = self { return true }
        return false
    }
}

/// Tracks only progressive clues for the current rendered exercise.
struct WordGameProgressiveHintProgress {
    private(set) var revealedTier = 0

    func canReveal(_ tier: ProgressiveHintTier) -> Bool {
        tier.rawValue == revealedTier + 1
    }

    mutating func recordReveal(_ tier: ProgressiveHintTier) -> Bool {
        guard canReveal(tier) else { return false }
        revealedTier = tier.rawValue
        return true
    }

    func assistanceForGrade(isCorrect: Bool, existingAssistance: Bool) -> Bool {
        existingAssistance || (isCorrect && revealedTier > 0)
    }
}

/// Captures one rendered exercise, even when the next exercise uses the same word ID.
struct BasicCategoryHintScope: Equatable {
    struct Learner: Equatable {
        let profileID: String
        let practiceSessionID: UUID
        let studyMode: DictionaryMode
    }

    let exerciseID: UUID
    let entryID: Int64
    let challenge: ChallengeKind
    let learner: Learner

    func canPresent(current: Self, roundLearner: Learner?, viewVisible: Bool, loading: Bool,
                    answering: Bool, roundFinished: Bool, existingHint: String?) -> Bool {
        self == current && roundLearner == learner && viewVisible && !loading
            && answering && !roundFinished && existingHint == nil
    }
}

/// Identity of the actual mounted learner/store, never a fallback profile or
/// a getter that opens a replacement container while validating authority.
struct WordGameMountedOwner: Equatable {
    let settingsID: ObjectIdentifier
    let profileID: String
    let createdAtMs: Int64
    let kind: ProfileKind
    let activation: UUID
    let contextID: ObjectIdentifier
    let containerID: ObjectIdentifier

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        origin: SavedWordProfileOrigin?) -> Self? {
        let profiles = settings.profiles.filter { $0.id == settings.activeProfileId }
        guard profiles.count == 1, let profile = profiles.first, let origin,
              origin.profileID == profile.id, origin.activation == settings.savedWordActivation,
              origin.containerID == ObjectIdentifier(context.container),
              settings.registeredModelContainerID(for: profile.id) == origin.containerID else { return nil }
        return .init(settingsID: ObjectIdentifier(settings), profileID: profile.id,
                     createdAtMs: profile.createdAtMs, kind: profile.kind,
                     activation: origin.activation, contextID: ObjectIdentifier(context),
                     containerID: origin.containerID)
    }
}

/// Immutable authority from a rendered launch control, before any presentation or lookup.
struct WordGameLaunchOrigin: Equatable {
    let owner: WordGameMountedOwner
    let practiceSessionID: UUID
    let mode: DictionaryMode

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        origin: SavedWordProfileOrigin?) -> Self? {
        guard let owner = WordGameMountedOwner.capture(settings: settings, context: context, origin: origin) else {
            return nil
        }
        return .init(owner: owner, practiceSessionID: settings.practiceSessionID, mode: settings.studyMode)
    }

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext,
                   origin: SavedWordProfileOrigin?) -> Bool {
        matches(Self.capture(settings: settings, context: context, origin: origin))
    }

    func matches(_ observed: Self?) -> Bool { observed == self }

    func receipt(source: GameDeckSource, roundSize: Int? = nil, isStarterRound: Bool = false,
                 priorityCardIds: [Int64] = []) -> WordGameLaunchReceipt {
        .init(id: UUID(), origin: self, source: source, roundSize: roundSize,
              isStarterRound: isStarterRound, priorityCardIds: priorityCardIds, readerBatch: nil)
    }

    func readerReceipt(_ batch: WordGameReaderBatch) -> WordGameLaunchReceipt? {
        guard batch.mode == mode else { return nil }
        return .init(id: UUID(), origin: self, source: .smartMix, roundSize: 10,
                     isStarterRound: false, priorityCardIds: batch.entries.map(\.entryID), readerBatch: batch)
    }

    /// Topic/Saved explicitly select the displayed dictionary direction.
    /// Only a still-current rendered control may make that intentional change.
    @MainActor
    func selectingDictionaryMode(_ displayedMode: DictionaryMode, settings: SettingsStore,
                                 context: ModelContext, origin: SavedWordProfileOrigin?) -> Self? {
        guard isCurrent(settings: settings, context: context, origin: origin),
              settings.mode == displayedMode else { return nil }
        settings.studyMode = displayedMode
        guard let updated = Self.capture(settings: settings, context: context, origin: origin),
              updated.owner == owner, updated.mode == displayedMode else { return nil }
        return updated
    }
}

/// Exact base-language dictionary hit, not a numeric-ID-only or partner-to-base mapping.
struct WordGameReaderLookupIdentity: Equatable {
    let entryID: Int64
    let language: Language
    let headword: String
    let preview: String

    func isValid(in mode: DictionaryMode) -> Bool {
        entryID > 0 && language == mode.base
            && !headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func matches(_ candidate: WordCardCandidate) -> Bool {
        entryID == candidate.entryId && language == candidate.language
            && headword.utf8.elementsEqual(candidate.headword.utf8)
            && preview.utf8.elementsEqual(candidate.preview.utf8)
    }
}

/// Only Reader's exact verified local lookups can authorize a previously absent
/// priority card. Saved/weak/comeback routes never receive this provenance.
struct WordGameReaderBatch: Equatable {
    let mode: DictionaryMode
    let repositoryID: ObjectIdentifier
    let entries: [WordGameReaderLookupIdentity]

    init?(mode: DictionaryMode, repositoryID: ObjectIdentifier, entries: [WordGameReaderLookupIdentity]) {
        guard !entries.isEmpty, entries.allSatisfy({ $0.isValid(in: mode) }),
              Set(entries.map(\.entryID)).count == entries.count else { return nil }
        self.mode = mode
        self.repositoryID = repositoryID
        self.entries = entries
    }

    func matches(_ candidate: WordCardCandidate) -> Bool {
        entries.contains { $0.matches(candidate) }
    }

    func exactOrderedCandidates(_ pool: [WordCardCandidate]) -> [WordCardCandidate]? {
        let grouped = Dictionary(grouping: pool, by: \.entryId)
        guard grouped.count == entries.count else { return nil }
        var ordered: [WordCardCandidate] = []
        for entry in entries {
            guard let matches = grouped[entry.entryID], matches.count == 1, let candidate = matches.first,
                  entry.matches(candidate) else { return nil }
            ordered.append(candidate)
        }
        return ordered
    }
}

struct WordGameStorageRequirements: Equatable {
    let existing: Bool
    let favorite: Bool

    func requiringExistingForCaptured(_ captured: Bool) -> Self {
        .init(existing: existing || captured, favorite: favorite)
    }
}

enum WordGamePriorityStoragePolicy {
    static func requirements(source: GameDeckSource, priorityIDs: [Int64],
                             readerBatch: WordGameReaderBatch?, mode: DictionaryMode,
                             repositoryID: ObjectIdentifier?, card: WordCardCandidate) -> WordGameStorageRequirements? {
        if !priorityIDs.isEmpty && !priorityIDs.contains(card.entryId) { return nil }
        if let batch = readerBatch {
            guard source == .smartMix, mode == batch.mode, repositoryID == batch.repositoryID,
                  priorityIDs == batch.entries.map(\.entryID), batch.matches(card) else { return nil }
            // The same writer still rejects any mismatched/suspended existing row.
            // Only this exact Reader lookup may create a previously absent priority card.
            return .init(existing: false, favorite: false)
        }
        let existing = !priorityIDs.isEmpty || source == .dueReviews || source == .weakWords
        return .init(existing: existing, favorite: source == .saved)
    }
}

struct WordGameLaunchReceipt: Identifiable, Equatable {
    let id: UUID
    let origin: WordGameLaunchOrigin
    let source: GameDeckSource
    let roundSize: Int?
    let isStarterRound: Bool
    let priorityCardIds: [Int64]
    let readerBatch: WordGameReaderBatch?

    @MainActor
    func isCurrent(settings: SettingsStore, context: ModelContext,
                   mountedOrigin: SavedWordProfileOrigin?) -> Bool {
        origin.isCurrent(settings: settings, context: context, origin: mountedOrigin)
    }
}

/// Presentation admission is latched once. WordGame repeats the exact check at
/// its own first mount; subsequent in-round language changes use its own fence.
struct WordGameLaunchPresentation: View {
    let receipt: WordGameLaunchReceipt
    @Environment(SettingsStore.self) private var settings
    @Environment(\.modelContext) private var context
    @Environment(\.savedWordProfileOrigin) private var origin
    @Environment(\.dismiss) private var dismiss
    @State private var admitted: Bool?

    var body: some View {
        Group {
            if admitted == true {
                WordGameView(launch: receipt)
            } else if admitted == false {
                NavigationStack {
                    ContentUnavailableView(AppLanguage.localized("Could not load this practice round"),
                                           systemImage: "exclamationmark.circle")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(AppLanguage.localized("Close")) { dismiss() }
                            }
                        }
                }
            } else {
                ProgressView()
            }
        }
        .onAppear {
            guard admitted == nil else { return }
            admitted = receipt.isCurrent(settings: settings, context: context, mountedOrigin: origin)
        }
    }
}

struct WordGameRoundOwner: Equatable {
    let mount: WordGameMountedOwner
    let learner: BasicCategoryHintScope.Learner
}

private struct WordGameRoundLoadScope: Equatable {
    let owner: WordGameRoundOwner
    var learner: BasicCategoryHintScope.Learner { owner.learner }
    let repository: ObjectIdentifier?
    let source: GameDeckSource
    let priorityCardIds: [Int64]
    let explicitSize: Int?
    let starter: Bool
    let readerBatch: WordGameReaderBatch?
}

private struct WordGameRoundLoadTaskKey: Equatable {
    let scope: WordGameRoundLoadScope?
    let visible: Bool
}

enum WordGameRoundReadError: Error {
    case duplicateProgress
    case incompleteProgressIdentity
    case staleOwner
}

/// The writer's existing exact display admission must also apply at selection.
/// A numeric ID can be reused or carry another pair's meaning; never infer
/// a cross-pair migration from that ID. Preserve old rows as unresolved.
struct WordGameStoredProgressIdentity {
    let entryID: Int64
    let lang: String
    let headword: String
    let preview: String
    let suspended: Bool

    init(entryID: Int64, lang: String, headword: String, preview: String, suspended: Bool) {
        self.entryID = entryID
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.suspended = suspended
    }

    @MainActor
    init(_ row: FlashcardProgress) {
        self.init(entryID: row.entryId, lang: row.lang, headword: row.headword, preview: row.preview,
                  suspended: row.isSuspended || row.vocabState == VocabState.suspended.rawValue)
    }

    func matches(_ card: WordCardCandidate) -> Bool {
        !suspended && entryID == card.entryId && lang == card.language.rawValue &&
            headword.utf8.elementsEqual(card.headword.utf8) &&
            preview.utf8.elementsEqual(card.preview.utf8)
    }
}

private enum WordGameWriteReason: String {
    case staleAuthority, dirtyMountedContext, invalidCandidate, duplicateProgress, missingExistingCard,
         mismatchedExistingCard, missingOrMismatchedFavorite, duplicateDailyLog,
         invalidGradeRequest, invalidDailyCounters, stageFailed, saveUnconfirmed, readbackUnconfirmed,
         readbackDailyMismatch, readbackTimestampMismatch, readbackProgressMismatch,
         readbackSkillMismatch, readbackIntervalMismatch, readbackFetchFailed,
         storageRequirementsUnavailable, queueStorageMismatch
}

enum WordGameStorageRejectionReason: String, Hashable, Sendable {
    case invalidCandidate, wrongBaseLanguage, missingRequirements, suspended,
         langMismatch, headwordMismatch, previewMismatch, missingExisting, favoriteMismatch
}

private enum WordGameWriteDiagnostic {
    // Bounded reason only. Never log learner identifiers, text, paths,
    // raw storage errors or any private payload; no new network telemetry.
    static let logger = Logger(subsystem: "tj.tajikdictionary", category: "PracticeSave")
    static func record(_ reason: WordGameWriteReason, detail: String? = nil) {
        if let detail, !detail.isEmpty {
            logger.error("Practice save guard: \(reason.rawValue, privacy: .public) [\(detail, privacy: .public)]")
        } else {
            logger.error("Practice save guard: \(reason.rawValue, privacy: .public)")
        }
    }
    static func recordFiltered(reasons: Set<WordGameStorageRejectionReason>) {
        let summary = reasons.map(\.rawValue).sorted().joined(separator: ",")
        logger.info("Practice queue filtered rows: [\(summary, privacy: .public)]")
    }
}

/// Immutable inputs captured from one fresh, non-writing context before the
/// first suspension. The legacy global recurring-mistake map has no owner
/// provenance; it is deliberately not read by this owner-qualified loader.
struct WordGameRoundReadSnapshot {
    let progressByID: [Int64: WordProgressSnapshot]
    private let storageByID: [Int64: WordGameStoredProgressIdentity]
    private let favoritesByID: [Int64: [SavedPracticeSource]]
    let studiedOrSkippedIDs: Set<Int64>
    let activeIDs: [Int64]
    let weakIDs: [Int64]
    let favorites: [SavedPracticeSource]
    let completedRounds: Int?
    let startOffset: Int

    init(progress: [WordProgressSnapshot], storageIdentities: [WordGameStoredProgressIdentity],
         favorites: [SavedPracticeSource], completedRounds: Int?, startOffset: Int) throws {
        var byID: [Int64: WordProgressSnapshot] = [:]
        for row in progress {
            guard byID.updateValue(row, forKey: row.entryId) == nil else {
                throw WordGameRoundReadError.duplicateProgress
            }
        }
        var identityByID: [Int64: WordGameStoredProgressIdentity] = [:]
        for row in storageIdentities {
            guard identityByID.updateValue(row, forKey: row.entryID) == nil else {
                throw WordGameRoundReadError.duplicateProgress
            }
        }
        guard Set(identityByID.keys) == Set(byID.keys) else {
            throw WordGameRoundReadError.incompleteProgressIdentity
        }
        self.progressByID = byID
        self.storageByID = identityByID
        let isSuspended: (WordProgressSnapshot) -> Bool = { identityByID[$0.entryId]?.suspended == true }
        self.studiedOrSkippedIDs = Set(progress.filter {
            isSuspended($0) || $0.isKnownSkipped || $0.lastReviewedAt != nil
        }.map(\.entryId))
        self.activeIDs = progress.filter {
            !isSuspended($0) && !$0.isKnownSkipped && $0.lastReviewedAt != nil
        }.map(\.entryId)
        self.weakIDs = progress.filter {
            !isSuspended($0) && !$0.isKnownSkipped && ($0.lapses > 0 || ($0.lastReviewedAt != nil && $0.masteryStage <= 1) || $0.stabilityDays < 2.0)
        }.map(\.entryId)
        self.favorites = favorites
        self.favoritesByID = Dictionary(grouping: favorites, by: \.entryID)
        self.completedRounds = completedRounds
        self.startOffset = startOffset
    }

    func activeIDs(forBaseLanguage lang: Language) -> [Int64] {
        activeIDs.filter { storageByID[$0]?.lang == lang.rawValue }
    }

    func weakIDs(forBaseLanguage lang: Language) -> [Int64] {
        weakIDs.filter { storageByID[$0]?.lang == lang.rawValue }
    }

    /// Read-only admission for candidates before rendering answer controls.
    /// The writer independently rechecks actual rows after async loading.
    func storageRejectionReason(for card: WordCardCandidate,
                                requirements: WordGameStorageRequirements) -> WordGameStorageRejectionReason? {
        guard card.entryId > 0,
              !card.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !card.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .invalidCandidate }
        if let existing = storageByID[card.entryId] {
            if existing.suspended { return .suspended }
            if existing.lang != card.language.rawValue { return .langMismatch }
            if !existing.headword.utf8.elementsEqual(card.headword.utf8) { return .headwordMismatch }
            if !existing.preview.utf8.elementsEqual(card.preview.utf8) { return .previewMismatch }
        } else if requirements.existing {
            return .missingExisting
        }
        if requirements.favorite {
            let source = card.savedSource ?? SavedPracticeSource(entryID: card.entryId,
                lang: card.language.rawValue, headword: card.headword, preview: card.preview)
            let matching = favoritesByID[source.entryID] ?? []
            guard matching.count == 1, let favorite = matching.first,
                  favorite.lang == source.lang,
                  favorite.headword.utf8.elementsEqual(source.headword.utf8),
                  favorite.preview.utf8.elementsEqual(source.preview.utf8) else { return .favoriteMismatch }
        }
        return nil
    }

    func canPersist(_ card: WordCardCandidate, requirements: WordGameStorageRequirements) -> Bool {
        storageRejectionReason(for: card, requirements: requirements) == nil
    }

    static func exactPriorityAdmission(requested: [Int64], ordered: [WordCardCandidate],
                                       admitted: [WordCardCandidate]) -> Bool {
        !requested.isEmpty && Set(requested).count == requested.count &&
            ordered.map(\.entryId) == requested && admitted.map(\.entryId) == requested
    }
}

enum WordGameOwnedWriteError: Error, Equatable {
    // The isolated context was discarded before a save was attempted.
    case notAttempted
    // A throwing SwiftData save has no success acknowledgement.
    case saveUnconfirmed
}

struct WordGameGradeRequest {
    let card: WordCardCandidate
    let isCorrect: Bool
    let usedHintOrNearMiss: Bool
    let responseMs: Int64
    let wasRetriedInRound: Bool
    let skill: LearningSkill
    let confidence: ConfidenceLevel?
    let isCollocation: Bool
    let isFormPrompt: Bool
    let ratingOverride: FsrsRating?
    let sessionID: String
    let actualText: String
    let requireExistingCard: Bool
    let requireMatchingFavorite: Bool
    let now: Date
}

struct WordGameGradeACK {
    let independentCorrect: Bool
    let xpAwarded: Int
    let newlyLearned: Bool
}

struct WordGameCommittedRoundSnapshot {
    let progress: [WordProgressSnapshot]
    let logs: [DailyStudySnapshot]
}

/// The mounted context is never written or rolled back here. Every admitted
/// action gets one fresh, initially clean writer for the same registered store.
@MainActor
enum WordGameOwnedWriter {
    static func transaction<Value>(
        container: ModelContainer,
        authorize: () -> Bool,
        beforeSave: () throws -> Void = {},
        stage: (ModelContext) throws -> Value
    ) throws -> Value {
        guard authorize() else {
            WordGameWriteDiagnostic.record(.staleAuthority)
            throw WordGameOwnedWriteError.notAttempted
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let value: Value
        do {
            value = try stage(context)
            try beforeSave()
            guard authorize() else {
                WordGameWriteDiagnostic.record(.staleAuthority)
                throw WordGameOwnedWriteError.notAttempted
            }
        } catch {
            if !(error is WordGameOwnedWriteError) { WordGameWriteDiagnostic.record(.stageFailed) }
            context.rollback()
            throw WordGameOwnedWriteError.notAttempted
        }
        do {
            try context.save()
            return value
        } catch {
            context.rollback()
            // Do not blindly retry this exercise when commit outcome is unknown.
            WordGameWriteDiagnostic.record(.saveUnconfirmed)
            throw WordGameOwnedWriteError.saveUnconfirmed
        }
    }

    /// Exact local display identity is necessary, not cross-revision sense proof.
    /// Never adopt an unresolved numeric ID or overwrite an existing meaning.
    private static func checkedCard(_ card: WordCardCandidate, context: ModelContext,
                                    requireExisting: Bool, requireFavorite: Bool) throws -> FlashcardProgress? {
        let id = card.entryId
        guard id > 0, !card.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !card.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            WordGameWriteDiagnostic.record(.invalidCandidate)
            throw WordGameOwnedWriteError.notAttempted
        }
        var descriptor = FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == id })
        descriptor.fetchLimit = 2
        let rows = try context.fetch(descriptor)
        guard rows.count <= 1 else {
            WordGameWriteDiagnostic.record(.duplicateProgress)
            throw WordGameOwnedWriteError.notAttempted
        }
        let existing = rows.first
        if let existing {
            guard WordGameStoredProgressIdentity(existing).matches(card) else {
                WordGameWriteDiagnostic.record(.mismatchedExistingCard)
                throw WordGameOwnedWriteError.notAttempted
            }
        } else if requireExisting {
            WordGameWriteDiagnostic.record(.missingExistingCard)
            throw WordGameOwnedWriteError.notAttempted
        }
        if requireFavorite {
            let source = card.savedSource ?? SavedPracticeSource(entryID: id, lang: card.language.rawValue,
                                                               headword: card.headword, preview: card.preview)
            let favoriteID = source.entryID
            var favorites = FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == favoriteID })
            favorites.fetchLimit = 2
            let matching = try context.fetch(favorites)
            guard matching.count == 1, let favorite = matching.first,
                  favorite.lang == source.lang,
                  favorite.headword.utf8.elementsEqual(source.headword.utf8),
                  favorite.preview.utf8.elementsEqual(source.preview.utf8) else {
                WordGameWriteDiagnostic.record(.missingOrMismatchedFavorite)
                throw WordGameOwnedWriteError.notAttempted
            }
        }
        return existing
    }

    private static func checkedDay(_ key: String, context: ModelContext) throws -> DailyStudyLog {
        var descriptor = FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key })
        descriptor.fetchLimit = 2
        let rows = try context.fetch(descriptor)
        guard rows.count <= 1 else {
            WordGameWriteDiagnostic.record(.duplicateDailyLog)
            throw WordGameOwnedWriteError.notAttempted
        }
        if let existing = rows.first { return existing }
        let day = DailyStudyLog(dateKey: key)
        context.insert(day)
        return day
    }

    static func grade(_ request: WordGameGradeRequest, container: ModelContainer,
                      authorize: () -> Bool, beforeSave: () throws -> Void = {},
                      beforeReadback: (Int) throws -> Void = { _ in }) throws -> WordGameGradeACK {
        guard request.responseMs >= 0,
              request.isCorrect ? request.ratingOverride != .again :
                (request.ratingOverride == nil || request.ratingOverride == .again)
        else {
            WordGameWriteDiagnostic.record(.invalidGradeRequest)
            throw WordGameOwnedWriteError.notAttempted
        }
        let (ack, day, progress, skills, intervalDays, easeFactor) = try transaction(
            container: container, authorize: authorize, beforeSave: beforeSave
        ) { context in
            let card = request.card
            let now = request.now
            let isCorrect = request.isCorrect
            let assisted = isCorrect && (request.usedHintOrNearMiss || request.wasRetriedInRound ||
                request.confidence == .guessed || request.ratingOverride == .hard)
            let independent = isCorrect && !assisted
            let usedHintOrNearMiss = request.usedHintOrNearMiss || assisted
            let responseMs = request.responseMs
            let wasRetriedInRound = request.wasRetriedInRound
            let skill = request.skill
            let confidence = request.confidence
            let isCollocation = request.isCollocation
            let isFormPrompt = request.isFormPrompt
            let ratingOverride: FsrsRating? = assisted ? .hard : request.ratingOverride
            let existing = try checkedCard(card, context: context,
                                           requireExisting: request.requireExistingCard,
                                           requireFavorite: request.requireMatchingFavorite)
            let (updated, xpAwarded, firstReview) = WordGameEngine.evaluateAnswer(
                existing: existing?.snapshot,
                entryId: card.entryId,
                isCorrect: isCorrect,
                usedHintOrNearMiss: usedHintOrNearMiss,
                responseMs: responseMs,
                wasRetriedInRound: wasRetriedInRound,
                now: now
            )
            let newlyLearned = independent && firstReview
            let currentFsrs = existing.map { skillState($0) } ?? FsrsState()
            let elapsedDays = existing?.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0.0
            let fsrsRating = FsrsScheduler.ratingForGameOutcome(
                isCorrect: isCorrect,
                usedHintOrNearMiss: usedHintOrNearMiss,
                wasRetriedInRound: wasRetriedInRound,
                explicitOverride: ratingOverride
            )
            let fsrsRes = FsrsScheduler.review(
                current: currentFsrs,
                rating: fsrsRating,
                elapsedDays: elapsedDays,
                now: now,
                context: ReviewContext(
                    skill: skill,
                    confidence: confidence,
                    isCollocation: isCollocation,
                    isFormPrompt: isFormPrompt,
                    grantsIndependentSkillEvidence: independent
                )
            )

            let saved: FlashcardProgress
            if let existing {
                saved = existing
                existing.masteryStage = updated.masteryStage
                existing.stabilityDays = fsrsRes.state.stabilityDays
                existing.repetitions = fsrsRes.state.reps
                existing.lapses = fsrsRes.state.lapses
                existing.lastReviewedAt = now
                existing.nextReviewAt = fsrsRes.nextReviewAt
                existing.intervalDays = max(1, fsrsRes.intervalDays)
                existing.difficulty = fsrsRes.state.difficulty
                existing.vocabState = fsrsRes.state.vocabState.rawValue
                existing.recognitionReps = fsrsRes.state.recognitionReps
                existing.productionReps = fsrsRes.state.productionReps
                existing.contextReps = fsrsRes.state.contextReps
                existing.listeningReps = fsrsRes.state.listeningReps
                existing.formReps = fsrsRes.state.formReps
                existing.collocationReps = fsrsRes.state.collocationReps
                existing.calibratedGuesses = fsrsRes.state.calibratedGuesses
                existing.overconfidentErrors = fsrsRes.state.overconfidentErrors
            } else {
                saved = FlashcardProgress(
                    entryId: card.entryId,
                    lang: card.language.rawValue,
                    headword: card.headword,
                    preview: card.preview,
                    repetitions: fsrsRes.state.reps,
                    intervalDays: max(1, fsrsRes.intervalDays),
                    easeFactor: 2.5,
                    nextReviewAt: fsrsRes.nextReviewAt,
                    masteryStage: updated.masteryStage,
                    stabilityDays: fsrsRes.state.stabilityDays,
                    lapses: fsrsRes.state.lapses,
                    lastReviewedAt: now,
                    isKnownSkipped: false,
                    difficulty: fsrsRes.state.difficulty,
                    vocabState: fsrsRes.state.vocabState.rawValue,
                    recognitionReps: fsrsRes.state.recognitionReps,
                    productionReps: fsrsRes.state.productionReps,
                    contextReps: fsrsRes.state.contextReps,
                    listeningReps: fsrsRes.state.listeningReps,
                    formReps: fsrsRes.state.formReps,
                    collocationReps: fsrsRes.state.collocationReps,
                    calibratedGuesses: fsrsRes.state.calibratedGuesses,
                    overconfidentErrors: fsrsRes.state.overconfidentErrors
                )
                context.insert(saved)
            }

            if !isCorrect {
                let previous = try context.fetch(FetchDescriptor<ErrorEventRecord>(
                    sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
                ))
                // Always preserve the actual error from this acknowledged grade;
                // discard only older previous records beyond the local cap.
                for old in previous.dropFirst(499) { context.delete(old) }
                context.insert(ErrorEventRecord(
                    category: "vocab:\(card.language.rawValue)", source: "word_game",
                    itemId: "\(card.entryId)", sessionId: request.sessionID,
                    expectedText: card.preview, actualText: request.actualText, createdAt: now
                ))
            }

            let today = try checkedDay(WordGameEngine.dateKey(for: now), context: context)
            let activeSecs = Int(max(1, (min(responseMs, 60_000) + 500) / 1000))
            guard today.wordsReviewed >= 0, today.wordsReviewed < Int.max,
                  today.wordsLearned >= 0, today.wordsLearned < Int.max,
                  today.xpEarned >= 0, today.xpEarned <= Int.max - xpAwarded,
                  today.studySeconds >= 0, today.studySeconds <= Int.max - activeSecs,
                  (0...today.wordsReviewed).contains(today.correctReviews)
            else {
                WordGameWriteDiagnostic.record(.invalidDailyCounters)
                throw WordGameOwnedWriteError.notAttempted
            }
            today.wordsReviewed += 1
            if newlyLearned { today.wordsLearned += 1 }
            today.xpEarned += xpAwarded
            today.studySeconds += activeSecs
            if independent { today.correctReviews += 1 }
            return (WordGameGradeACK(independentCorrect: independent, xpAwarded: xpAwarded, newlyLearned: newlyLearned),
                    today.snapshot, saved.snapshot, skillState(saved), saved.intervalDays, saved.easeFactor)
        }
        // Save has returned successfully. A transient read/fetch failure may
        // recover through one additional fresh, non-writing context. Never
        // replay the grade, never accept an approximate timestamp, never
        // regain authority once an owner/receipt check failed.
        let key = day.dateKey
        for attempt in 0..<2 {
            guard authorize() else {
                WordGameWriteDiagnostic.record(.staleAuthority)
                throw WordGameOwnedWriteError.saveUnconfirmed
            }
            var exact = false
            do {
                try beforeReadback(attempt)
                let reader = ModelContext(container)
                reader.autosaveEnabled = false
                let days = try reader.fetch(FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key }))
                if days.count != 1 || days.first?.snapshot != day {
                    WordGameWriteDiagnostic.record(.readbackDailyMismatch)
                } else if let card = try checkedCard(request.card, context: reader, requireExisting: true,
                                                     requireFavorite: request.requireMatchingFavorite) {
                    let observed = card.snapshot
                    if observed.lastReviewedAt != progress.lastReviewedAt || observed.nextReviewAt != progress.nextReviewAt {
                        WordGameWriteDiagnostic.record(.readbackTimestampMismatch)
                    } else if observed != progress {
                        WordGameWriteDiagnostic.record(.readbackProgressMismatch)
                    } else if skillState(card) != skills {
                        WordGameWriteDiagnostic.record(.readbackSkillMismatch)
                    } else if card.intervalDays != intervalDays || card.easeFactor != easeFactor {
                        WordGameWriteDiagnostic.record(.readbackIntervalMismatch)
                    } else {
                        exact = true
                    }
                } else {
                    WordGameWriteDiagnostic.record(.missingExistingCard)
                }
            } catch {
                // Do not log exceptions or account/content details from storage.
                WordGameWriteDiagnostic.record(.readbackFetchFailed)
            }
            guard authorize() else {
                WordGameWriteDiagnostic.record(.staleAuthority)
                throw WordGameOwnedWriteError.saveUnconfirmed
            }
            if exact { return ack }
        }
        WordGameWriteDiagnostic.record(.readbackUnconfirmed)
        throw WordGameOwnedWriteError.saveUnconfirmed
    }

    private static func skillState(_ row: FlashcardProgress) -> FsrsState {
        FsrsState(stabilityDays: row.stabilityDays, difficulty: row.difficulty,
                  reps: row.repetitions, lapses: row.lapses,
                  vocabState: VocabState(rawValue: row.vocabState) ?? .learning,
                  recognitionReps: row.recognitionReps, productionReps: row.productionReps,
                  contextReps: row.contextReps, listeningReps: row.listeningReps,
                  formReps: row.formReps, collocationReps: row.collocationReps,
                  calibratedGuesses: row.calibratedGuesses, overconfidentErrors: row.overconfidentErrors)
    }

    static func markKnown(_ card: WordCardCandidate, now: Date, requireExisting: Bool,
                          requireFavorite: Bool, container: ModelContainer,
                          authorize: () -> Bool, beforeSave: () throws -> Void = {}) throws {
        try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let existing = try checkedCard(card, context: context, requireExisting: requireExisting,
                                           requireFavorite: requireFavorite)
            let future = now.addingTimeInterval(180 * WordGameEngine.daySeconds)
            if let existing {
                existing.isKnownSkipped = true
                existing.masteryStage = 4
                existing.stabilityDays = max(existing.stabilityDays, 180)
                existing.nextReviewAt = max(existing.nextReviewAt, future)
            } else {
                context.insert(FlashcardProgress(
                    entryId: card.entryId,
                    lang: card.language.rawValue,
                    headword: card.headword,
                    preview: card.preview,
                    repetitions: 0,
                    intervalDays: 180,
                    easeFactor: 2.5,
                    nextReviewAt: future,
                    masteryStage: 4,
                    stabilityDays: 180,
                    lapses: 0,
                    lastReviewedAt: nil,
                    isKnownSkipped: true
                ))
            }
        }
    }

    static func completeRound(now: Date, container: ModelContainer,
                              authorize: () -> Bool, beforeSave: () throws -> Void = {}) throws -> WordGameCommittedRoundSnapshot {
        try transaction(container: container, authorize: authorize, beforeSave: beforeSave) { context in
            let key = WordGameEngine.dateKey(for: now)
            let today = try checkedDay(key, context: context)
            guard today.roundsCompleted >= 0, today.roundsCompleted < Int.max,
                  today.xpEarned >= 0, today.xpEarned <= Int.max - 20 else {
                WordGameWriteDiagnostic.record(.invalidDailyCounters)
                throw WordGameOwnedWriteError.notAttempted
            }
            today.roundsCompleted += 1
            today.xpEarned += 20
            let progress = try context.fetch(FetchDescriptor<FlashcardProgress>()).map(\.snapshot)
            let logs = try context.fetch(FetchDescriptor<DailyStudyLog>()).map(\.snapshot)
                .filter { $0.dateKey != key } + [today.snapshot]
            return WordGameCommittedRoundSnapshot(progress: progress, logs: logs)
        }
    }
}

private struct WordGameRoundSetup {
    let scope: WordGameRoundLoadScope
    let resolvedSize: Int
    let rotation: Int
    let preferStarter: Bool
    let readSnapshotSucceeded: Bool
}

private struct WordGameRoundLoadFailure {
    let generation: Int
    let receipt: UUID
    let setup: WordGameRoundSetup
}

private struct WordGameDelayedRoundAuthority: Equatable {
    let generation: Int
    let receipt: UUID
    let scope: WordGameRoundLoadScope
    let exercise: UUID
    let rewardID: UUID
}

/// Raw UTF-8 equality, not Swift's canonically equivalent String equality,
/// is required for the actual displayed attempt and feedback inputs.
struct WordGameMistakeText: Equatable {
    let value: String
    init(_ value: String) { self.value = value }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.value.utf8.elementsEqual(rhs.value.utf8) }
}

struct WordGameMistakeFeedbackScope: Equatable {
    let revision: UUID
    let roundReceipt: UUID
    let exercise: UUID
    let owner: WordGameRoundOwner
    let ownerProfileID: WordGameMistakeText
    let repositoryID: ObjectIdentifier?
    let entryID: Int64
    let challenge: ChallengeKind
    let attempt: WordGameMistakeText
    let buildTarget: WordGameMistakeText
    let displayedTarget: WordGameMistakeText
    let headword: WordGameMistakeText
    let preview: WordGameMistakeText
    let posLabel: WordGameMistakeText?
    let hintTag: WordGameMistakeText?
    let example: WordGameMistakeText?
    let targetLanguage: WordGameMistakeText
    let presentationLanguage: WordGameMistakeText
    let learnerLevel: WordGameMistakeText
}

/// Retiring an attempt clears its presentation, never its physical request.
/// Only that request's actual return releases the drain slot.
struct WordGameMistakeFeedbackState {
    struct Request: Equatable {
        let id: UUID
        let scope: WordGameMistakeFeedbackScope
    }
    private struct Display {
        let scope: WordGameMistakeFeedbackScope
        let text: String
    }

    private(set) var revision = UUID()
    private var display: Display?
    private var physicalRequest: Request?
    var isDraining: Bool { physicalRequest != nil }

    mutating func retirePresentation() {
        revision = UUID()
        display = nil
    }

    func explanation(for current: WordGameMistakeFeedbackScope?) -> String? {
        guard let current, current.revision == revision, display?.scope == current else { return nil }
        return display?.text
    }

    @discardableResult
    mutating func publishLocal(_ text: String, scope: WordGameMistakeFeedbackScope,
                               current: WordGameMistakeFeedbackScope?) -> Bool {
        guard scope.revision == revision, scope == current else { return false }
        display = Display(scope: scope, text: text)
        return true
    }

    mutating func begin(scope: WordGameMistakeFeedbackScope,
                        current: WordGameMistakeFeedbackScope?) -> Request? {
        guard physicalRequest == nil, scope == current, explanation(for: scope) != nil else { return nil }
        let request = Request(id: UUID(), scope: scope)
        physicalRequest = request
        return request
    }

    @discardableResult
    mutating func finish(_ request: Request, response: String?, current: WordGameMistakeFeedbackScope?,
                         cancelled: Bool) -> Bool {
        guard physicalRequest == request else { return false }
        physicalRequest = nil
        guard !cancelled, let response else { return false }
        return publishLocal(response, scope: request.scope, current: current)
    }
}

/// Reporting needs a separately approved owner-bound transport and actual
/// acknowledgement. While that boundary is held, show only a local status.
enum WordGameAnswerReportPresentation {
    static func showsUnavailable(kind: ProfileKind?, current: Bool,
                                 hasAttempt: Bool, answering: Bool) -> Bool {
        kind == .adult && current && hasAttempt && !answering
    }
}

struct WordGameView: View {
    @ScaledMetric(relativeTo: .title) private var textSize24: CGFloat = 24
    @ScaledMetric(relativeTo: .title) private var textSize26: CGFloat = 26
    @ScaledMetric(relativeTo: .title) private var textSize21: CGFloat = 21
    let launch: WordGameLaunchReceipt
    private var source: GameDeckSource { launch.source }
    private var roundSize: Int? { launch.roundSize }
    private var isStarterRound: Bool { launch.isStarterRound }
    private var priorityCardIds: [Int64] { launch.priorityCardIds }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dictionaryRepository) private var repository
    @Environment(\.modelContext) private var modelContext
    @Environment(\.savedWordProfileOrigin) private var savedWordOrigin
    @Environment(SettingsStore.self) private var settings

    @Query(sort: \FavoriteItem.addedAt, order: .reverse) private var favorites: [FavoriteItem]
    @Query private var progress: [FlashcardProgress]
    @Query private var dailyLogs: [DailyStudyLog]

    @State private var queue: [GameRoundItem] = []
    // Existing-on-load and acknowledged-on-answer cards may not silently
    // re-create a deleted row on a later answer in this same round.
    @State private var expectedExistingCardIDs: Set<Int64> = []
    @State private var initialCount: Int = 0
    @State private var graduatedCount: Int = 0
    @State private var isLoading = true
    @State private var mountAttempted = false
    @State private var mountedOwner: WordGameMountedOwner?
    @State private var acceptedRoundSetups = 0
    @State private var activeRoundLoadReceipt: UUID?
    @State private var readyRoundActionReceipt: UUID?
    @State private var resolvedRoundLoadScope: WordGameRoundLoadScope?
    @State private var roundLoadFailure: WordGameRoundLoadFailure?

    // Active card state
    @State private var cardPresentedAt: Date = .now
    @State private var typedAnswer: String = ""
    @State private var selectedChoice: String?
    @State private var usedHint: Bool = false
    @State private var hintsUsedOnCard: Int = 0
    @State private var cardPhase: CardPhase = .answering
    @State private var lastAttempt: String = ""
    @State private var lastAttemptWasNearMiss: Bool = false
    @State private var wrongAttemptCountOnCard: Int = 0
    @State private var progressiveHintText: String? = nil
    @State private var progressiveHintProgress = WordGameProgressiveHintProgress()
    @State private var categoryHintExercise = UUID()
    @State private var categoryHintViewVisible = false
    @State private var categoryHintRoundLearner: BasicCategoryHintScope.Learner?
    @State private var consecutiveMisses: Int = 0
    @State private var mistakeFeedback = WordGameMistakeFeedbackState()
    @State private var pendingMcGuessWindow: Bool = false
    @State private var pendingMultipleChoice = false
    @State private var committedEvaluationExercise: UUID?
    @State private var writeFailure: WordGameOwnedWriteError?
    // Explicit practice-only continuation has no durable write/bonus authority.
    @State private var localPractice: WordGameLocalPracticeState?
    @State private var localPracticeRoute: WordGameDelayedRoundAuthority?
    @State private var localPracticeAnswer = ""
    @State private var pendingCompletion: WordGameDelayedRoundAuthority?
    @State private var committedRoundSnapshot: WordGameCommittedRoundSnapshot?
    @State private var showSentenceTranslation: Bool = false
    @State private var selectedConfidence: ConfidenceLevel? = nil
    @State private var roundSessionId: String = UUID().uuidString
    /// Lingvist-style inline answer field focus.
    @State private var answerFocused = false
    @State private var localKeyboardFocusPulse: UUID?

    // Round metrics
    @State private var roundRewardID: UUID? = nil
    @State private var roundGeneration: Int = 0
    @State private var comboCount: Int = 0
    @State private var sessionXp: Int = 0
    @State private var firstTryCorrectCount: Int = 0
    @State private var dismissedGoal = false
    @State private var totalAttempts: Int = 0
    @State private var newlyLearnedInRound: Int = 0
    @State private var roundFinished = false
    @State private var lexiconStats: LexiconStats = .fallback

    private var currentItem: GameRoundItem? { queue.first }

    private var currentCategoryHintLearner: BasicCategoryHintScope.Learner {
        .init(profileID: settings.activeProfile.id, practiceSessionID: settings.practiceSessionID,
              studyMode: settings.studyMode)
    }

    private var currentMountedOwner: WordGameMountedOwner? {
        WordGameMountedOwner.capture(settings: settings, context: modelContext, origin: savedWordOrigin)
    }

    private var roundLoadScope: WordGameRoundLoadScope? {
        guard let mountedOwner, currentMountedOwner == mountedOwner else { return nil }
        let learner = BasicCategoryHintScope.Learner(
            profileID: mountedOwner.profileID, practiceSessionID: settings.practiceSessionID,
            studyMode: settings.studyMode
        )
        let repositoryID = repository.map { ObjectIdentifier($0) }
        if let batch = launch.readerBatch {
            guard learner.studyMode == batch.mode, repositoryID == batch.repositoryID,
                  learner.practiceSessionID == launch.origin.practiceSessionID,
                  source == .smartMix, priorityCardIds == batch.entries.map(\.entryID) else { return nil }
        }
        return .init(
            owner: WordGameRoundOwner(mount: mountedOwner, learner: learner),
            repository: repositoryID,
            source: source,
            priorityCardIds: priorityCardIds,
            explicitSize: roundSize,
            starter: isStarterRound,
            readerBatch: launch.readerBatch
        )
    }

    private func readRoundSnapshot(_ scope: WordGameRoundLoadScope) throws -> WordGameRoundReadSnapshot {
        guard roundLoadScope == scope else { throw WordGameRoundReadError.staleOwner }
        let readContext = ModelContext(modelContext.container)
        readContext.autosaveEnabled = false
        let storedRows = try readContext.fetch(FetchDescriptor<FlashcardProgress>())
        let cards = storedRows.map(\.snapshot)
        let identities = storedRows.map { WordGameStoredProgressIdentity($0) }
        let saved = try readContext.fetch(FetchDescriptor<FavoriteItem>(
            sortBy: [SortDescriptor(\FavoriteItem.addedAt, order: .reverse)]
        )).map { SavedPracticeSource(entryID: $0.entryId, lang: $0.lang, headword: $0.headword, preview: $0.preview) }
        let logs = try readContext.fetch(FetchDescriptor<DailyStudyLog>())
        let completed = WordGameEngine.checkedCompletedRounds(logs: logs.map(\.snapshot))
        let offset = settings.hasCompletedPlacement ? settings.placementBaselineWords : 0
        guard roundLoadScope == scope else { throw WordGameRoundReadError.staleOwner }
        return try .init(progress: cards, storageIdentities: identities, favorites: saved,
                         completedRounds: completed, startOffset: offset)
    }

    private var delayedRoundAuthority: WordGameDelayedRoundAuthority? {
        guard localPractice == nil, categoryHintViewVisible, !isLoading, !roundFinished, roundLoadFailure == nil,
              writeFailure != .saveUnconfirmed, pendingCompletion == nil,
              let receipt = readyRoundActionReceipt, receipt == activeRoundLoadReceipt,
              let scope = resolvedRoundLoadScope, scope == roundLoadScope,
              let rewardID = roundRewardID else { return nil }
        return .init(generation: roundGeneration, receipt: receipt, scope: scope,
                     exercise: categoryHintExercise, rewardID: rewardID)
    }

    private func canUseRenderedRoundAction(_ authority: WordGameDelayedRoundAuthority?, item: GameRoundItem) -> Bool {
        guard let authority else { return false }
        return canDispatchDelayedRoundAction(authority) && currentItem == item
    }

    private func canDispatchDelayedRoundAction(_ authority: WordGameDelayedRoundAuthority) -> Bool {
        !Task.isCancelled && delayedRoundAuthority == authority
    }

    var body: some View {
        let displayedScope = roundLoadScope
        let taskKey = WordGameRoundLoadTaskKey(scope: displayedScope, visible: categoryHintViewVisible)
        return NavigationStack {
            Group {
                if let localPractice {
                    if localPracticeRouteCurrent {
                        localPracticeView(localPractice)
                    } else {
                        ContentUnavailableView(AppLanguage.localized("Could not load this practice round"),
                                               systemImage: "exclamationmark.circle")
                    }
                } else if writeFailure == .saveUnconfirmed {
                    ContentUnavailableView {
                        Label(AppLanguage.localized("Could not confirm saved practice"), systemImage: "exclamationmark.circle")
                    } description: {
                        Text(AppLanguage.localized("Practice only — progress not saved"))
                    } actions: {
                        localContinuationButton()
                    }
                } else if !mountAttempted {
                    ProgressView()
                } else if displayedScope == nil {
                    ContentUnavailableView(AppLanguage.localized("Could not load this practice round"),
                                           systemImage: "exclamationmark.circle")
                } else if isLoading || resolvedRoundLoadScope != displayedScope {
                    ProgressView()
                } else if let failure = roundLoadFailure, failure.setup.scope == displayedScope {
                    ContentUnavailableView {
                        Label(AppLanguage.localized("Could not load this practice round"), systemImage: "exclamationmark.circle")
                    } description: {
                        EmptyView()
                    } actions: {
                        Button(AppLanguage.localized("Retry practice round")) {
                            Task { await startNewRound(retry: failure) }
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                } else if initialCount == 0 {
                    ContentUnavailableView(
                        AppLanguage.localized( "Nothing to practice yet"),
                        systemImage: "sparkles",
                        description: Text(AppLanguage.localized( "Save a few words or choose Smart Mix to start learning."))
                    )
                } else if roundFinished, let snapshot = committedRoundSnapshot, let displayedScope {
                    roundSummaryView(snapshot: snapshot, scope: displayedScope)
                } else if let completion = pendingCompletion {
                    completionPendingView(completion)
                } else if let item = currentItem {
                    activeGameView(item: item)
                }
            }
            .navigationTitle(localPractice == nil ? source.title : AppLanguage.localized("Practice only"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        mistakeFeedback.retirePresentation()
                        categoryHintViewVisible = false
                        categoryHintExercise = UUID()
                        readyRoundActionReceipt = nil
                        activeRoundLoadReceipt = nil
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(AppLanguage.localized( "Close"))
                }
                if localPractice == nil, let displayedScope, displayedScope.readerBatch == nil {
                    ToolbarItem(placement: .principal) {
                        roundLanguageMenu(scope: displayedScope)
                    }
                }
                if localPractice == nil && displayedScope != nil && !isLoading && resolvedRoundLoadScope == displayedScope
                    && roundLoadFailure == nil && !roundFinished && initialCount > 0 {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 8) {
                            if comboCount >= 2 {
                                Label("\(comboCount)×", systemImage: "flame.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.orange)
                            }
                            Text("+\(sessionXp) XP")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }
        }
        .task(id: taskKey) {
            guard taskKey.visible, let displayedScope = taskKey.scope else { return }
            await startNewRound(for: displayedScope)
        }
        .onAppear {
            if !mountAttempted {
                if launch.isCurrent(settings: settings, context: modelContext, mountedOrigin: savedWordOrigin) {
                    mountedOwner = launch.origin.owner
                }
                mountAttempted = true
            }
            categoryHintViewVisible = true
        }
        .onChange(of: displayedScope) { _, newScope in
            // The complete scope already revokes delayed actions on the same turn.
            if resolvedRoundLoadScope != newScope {
                mistakeFeedback.retirePresentation()
                readyRoundActionReceipt = nil
                categoryHintExercise = UUID()
                categoryHintRoundLearner = nil
            }
            if let route = localPracticeRoute, route.scope != newScope {
                retireLocalPractice()
            }
            SpeechSpeaker.shared.stop()
        }
        .onChange(of: settings.appLanguage) { _, _ in mistakeFeedback.retirePresentation() }
        .onChange(of: settings.placementLevel) { _, _ in mistakeFeedback.retirePresentation() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { mistakeFeedback.retirePresentation() }
            if phase != .active, localPractice != nil { retireLocalPractice() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            mistakeFeedback.retirePresentation()
        }
        .onDisappear {
            mistakeFeedback.retirePresentation()
            if localPractice != nil { retireLocalPractice() }
            readyRoundActionReceipt = nil
            activeRoundLoadReceipt = nil
            categoryHintViewVisible = false
            categoryHintExercise = UUID()
            SpeechSpeaker.shared.stop()
        }
    }

    private func roundLanguageMenu(scope: WordGameRoundLoadScope) -> some View {
        Menu {
            Picker(AppLanguage.localized("Learning language"),
                   selection: Binding(get: { scope.learner.studyMode }, set: { mode in
                guard localPractice == nil, categoryHintViewVisible, roundLoadScope == scope,
                      writeFailure != .saveUnconfirmed, pendingCompletion == nil,
                      scope.readerBatch == nil, mode != scope.learner.studyMode else { return }
                mistakeFeedback.retirePresentation()
                readyRoundActionReceipt = nil
                activeRoundLoadReceipt = nil
                categoryHintExercise = UUID()
                categoryHintRoundLearner = nil
                SpeechSpeaker.shared.stop()
                DispatchQueue.main.async {
                    guard localPractice == nil, categoryHintViewVisible, roundLoadScope == scope,
                          writeFailure != .saveUnconfirmed, pendingCompletion == nil,
                          scope.readerBatch == nil, mode != scope.learner.studyMode else { return }
                    settings.studyMode = mode
                }
            })) {
                ForEach(DictionaryMode.allCases) { mode in
                    Text(verbatim: "\(mode.base.tag) ⇄ \(mode.partner.displayName)").tag(mode)
                }
            }
        } label: {
            VStack(spacing: 0) {
                Text(source.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                HStack(spacing: 3) {
                    Text(verbatim: "\(scope.learner.studyMode.base.tag) ⇄ \(scope.learner.studyMode.partner.tag)")
                    Image(systemName: "chevron.down")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
            }
        }
        .accessibilityLabel(Text(verbatim: "\(source.title), \(AppLanguage.localized("Learning language")): \(scope.learner.studyMode.base.displayName) ⇄ \(scope.learner.studyMode.partner.displayName)"))
    }

    @ViewBuilder
    private func activeGameView(item: GameRoundItem) -> some View {
        let renderedAuthority = delayedRoundAuthority
        let typingAnchorID = "wordgame-typing-anchor"
        let typingActive = item.challengeKind != .multipleChoice && !cardPhase.isFinished
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    ProgressView(
                        value: Double(graduatedCount),
                        total: Double(max(1, initialCount))
                    )
                    .tint(Color.accentColor)

                    HStack {
                        Text("\(graduatedCount) / \(initialCount) \(AppLanguage.localized( "learned"))")
                        Spacer()
                        if queue.count > 1 {
                            Text("\(queue.count) \(AppLanguage.localized( "in queue"))")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if isStarterRound && graduatedCount == 0 && wrongAttemptCountOnCard == 0 && cardPhase == .answering && item.challengeKind == .typing {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text(AppLanguage.localized( "Type the missing word — tap Hint for a letter"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(AppTheme.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if consecutiveMisses >= 3 && cardPhase == .answering {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLanguage.localized("Tricky stretch — want a gentler step?"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                        HStack(spacing: 12) {
                            if item.challengeKind != .multipleChoice && item.hasUsableMultipleChoices && WordGameTypingAdmission.fits(typedAnswer) {
                                Button(AppLanguage.localized("Multiple choice")) {
                                    guard canUseRenderedRoundAction(renderedAuthority, item: item), !pendingMultipleChoice,
                                          item.hasUsableMultipleChoices, WordGameTypingAdmission.fits(typedAnswer) else { return }
                                    if !queue.isEmpty {
                                        queue[0].challengeKind = .multipleChoice
                                        mistakeFeedback.retirePresentation()
                                        categoryHintExercise = UUID()
                                    }
                                    consecutiveMisses = 0
                                }
                                .font(.caption.weight(.semibold))
                            }
                            Button(AppLanguage.localized("End round & save")) {
                                guard let authority = renderedAuthority,
                                      canUseRenderedRoundAction(authority, item: item), !pendingMultipleChoice else { return }
                                requestRoundCompletion(authority)
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                lingvistPromptCard(item: item, renderedAuthority: renderedAuthority)

                if writeFailure == .notAttempted {
                    Label(AppLanguage.localized("Could not save this practice"), systemImage: "exclamationmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    localContinuationButton()
                }
                if pendingMcGuessWindow, renderedAuthority?.scope.owner.mount.kind == .adult {
                    Button(AppLanguage.localized("I guessed")) {
                        guard let authority = renderedAuthority,
                              canUseRenderedRoundAction(authority, item: item),
                              pendingMultipleChoice, pendingMcGuessWindow else { return }
                        pendingMcGuessWindow = false
                        completeAnswerImmediate(item: item, authority: authority,
                                                isCorrect: true, usedHintOrNearMiss: true,
                                                ratingOverride: .hard)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.small)
                }

                challengeArea(item: item, renderedAuthority: renderedAuthority)
                Color.clear
                    .frame(height: 1)
                    .id(typingAnchorID)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollAnchorOnKeyboard(proxy: proxy, id: typingAnchorID,
            scope: String(roundGeneration) + ":" + String(describing: item.id),
            isActive: typingActive, focusTrigger: answerFocused ? "focused" : nil,
            stillCurrent: {
                canUseRenderedRoundAction(renderedAuthority, item: item) && answerFocused && !cardPhase.isFinished
            })
        }
    }

    @ViewBuilder
    private func lingvistPromptCard(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Tag chips row + post-answer audio button
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        statusBadge(for: item)

                        if item.isCollocation {
                            tagChip(
                                text: AppLanguage.localized( "Collocation"),
                                foreground: .purple,
                                background: Color.purple.opacity(0.12)
                            )
                        } else if let pos = item.card.pos {
                            tagChip(
                                text: pos.label,
                                foreground: .secondary,
                                background: Color.secondary.opacity(0.12)
                            )
                        }

                        if let hintTag = item.clozePrompt?.hintTag, !hintTag.isEmpty {
                            tagChip(
                                text: hintTag,
                                foreground: AppTheme.accent,
                                background: AppTheme.accentSoft
                            )
                        }

                        if let topic = item.card.topic, !topic.isEmpty {
                            tagChip(
                                text: TopicLocalization.displayName(for: topic),
                                foreground: .secondary,
                                background: Color.secondary.opacity(0.10)
                            )
                        }
                    }
                }

                if (cardPhase == .revealed || cardPhase.isFinished),
                   settings.studyMode.partner.speechLocaleIdentifier != nil,
                   let speechText = speechSentence(for: item), !speechText.isEmpty {
                    Button {
                        guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                        SpeechSpeaker.shared.speak(
                            speechText,
                            language: settings.studyMode.partner,
                            rate: settings.avSpeechRate
                        )
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.subheadline)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.small)
                }
            }

            // Hero incomplete sentence or fallback headword
            if let prompt = item.clozePrompt {
                clozeSentenceText(prompt: prompt)
                    .font(.system(size: textSize21 * settings.fontScale.multiplier, weight: .medium))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(item.card.headword)
                    .font(.system(size: textSize26 * settings.fontScale.multiplier, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)

                let partnerTitle = settings.studyMode.partner.title
                Text("\(settings.studyMode.base.title) → \(partnerTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                if let cloze = item.clozeSentence {
                    Text(cloze)
                        .font(.title3.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Divider()

            // Bilingual translations (Base + Russian in EN mode when base != RU; Base only in RU mode)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    tajikTranslationRow(item: item)
                    if settings.studyMode.partner == .english && settings.studyMode.base != .russian {
                        russianTranslationRow(item: item)
                    }
                    sentenceTranslationSection(item: item, renderedAuthority: renderedAuthority)
                }
                Spacer(minLength: 0)
                if cardPhase == .revealed || cardPhase.isFinished,
                   let imageKey = WordImageCatalog.shared.imageKey(for: item.card.language, headword: item.card.headword) {
                    WordIllustrationView(imageKey: imageKey, size: 72, cornerRadius: 12)
                }
            }
        }
        .padding(18)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dismissesKeyboardOnTap()
    }

    private func clozeSentenceText(prompt: ClozePrompt) -> Text {
        let blankText: Text
        switch cardPhase {
        case .answering:
            let display = WordGameTypingAdmission.clozeEcho(typedAnswer)
            blankText = Text(display)
                .fontWeight(.bold)
                .foregroundColor(AppTheme.accent)
                .underline(true, color: AppTheme.accent)
        case .revealed:
            blankText = Text(prompt.target)
                .fontWeight(.bold)
                .foregroundColor(.orange)
                .underline(true, color: .orange)
        case .confirmed(let word, _, _):
            blankText = Text(word)
                .fontWeight(.bold)
                .foregroundColor(.green)
        }
        return Text(prompt.prefix) + blankText + Text(prompt.suffix)
    }

    @ViewBuilder
    private func tajikTranslationRow(item: GameRoundItem) -> some View {
        let baseLang = settings.studyMode.base
        HStack(alignment: .center, spacing: 8) {
            langBadge(baseLang.tag, color: baseLang.tagColor)
            Text(item.card.headword)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }

    @ViewBuilder
    private func russianTranslationRow(item: GameRoundItem) -> some View {
        let missingWordRu = item.clozePrompt?.translationRuHighlight?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ruWord = (missingWordRu?.isEmpty == false ? missingWordRu : nil) ?? item.previewRu
        if let ruWord, !ruWord.isEmpty {
            HStack(alignment: .center, spacing: 8) {
                langBadge("RU", color: Language.russian.tagColor)
                Text(ruWord)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func sentenceTranslationSection(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> some View {
        let baseSentence: String? = {
            switch settings.studyMode.base {
            case .uzbek: return item.clozePrompt?.translationUz
            case .russian: return item.clozePrompt?.translationRu
            default: return item.clozePrompt?.translationTg
            }
        }()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = (baseSentence?.isEmpty == false) ? baseSentence : nil
        let ruSentence: String? = (settings.studyMode.partner == .english && settings.studyMode.base != .russian)
            ? item.clozePrompt?.translationRu?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let cleanRu = (ruSentence?.isEmpty == false) ? ruSentence : nil

        if cleanBase != nil || cleanRu != nil {
            let revealedOrToggled = showSentenceTranslation || cardPhase == .revealed || cardPhase.isFinished
            if !revealedOrToggled && cardPhase == .answering {
                Button(AppLanguage.localized("Sentence translation")) {
                    guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                    showSentenceTranslation = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.adaptiveBorderless)
            } else if revealedOrToggled {
                VStack(alignment: .leading, spacing: 3) {
                    if let cleanBase {
                        Text(cleanBase)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let cleanRu {
                        Text(cleanRu)
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.85))
                    }
                }
            }
        }
    }

    private func langBadge(_ code: String, color: Color) -> some View {
        Text(code)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func tagChip(text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(background, in: Capsule())
    }

    @ViewBuilder
    private func statusBadge(for item: GameRoundItem) -> some View {
        let (label, color): (String, Color) = {
            if item.hadMistakeInRound {
                let remaining = max(1, item.requiredCorrectInRound - item.correctInRound)
                return ("\(AppLanguage.localized( "Practice")) ×\(remaining)", .orange)
            } else if item.isNewWord {
                return (AppLanguage.localized( "New"), .blue)
            } else {
                return (AppLanguage.localized( "Review"), .green)
            }
        }()

        Text(label)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func challengeArea(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> some View {
        switch item.challengeKind {
        case .multipleChoice:
            VStack(spacing: 10) {
                ForEach(item.choices, id: \.self) { choice in
                    Button {
                        handleMultipleChoice(choice, item: item, renderedAuthority: renderedAuthority)
                    } label: {
                        HStack {
                            Text(choice)
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(
                            choiceBackground(choice: choice, correct: item.targetAnswer),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                    .buttonStyle(.adaptivePlain)
                    .disabled(selectedChoice != nil || pendingMultipleChoice || cardPhase == .revealed)
                }
            }

            if cardPhase == .revealed {
                mistakeDiagnosisSection(item: item, renderedAuthority: renderedAuthority)
                Button {
                    guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                    requeueAfterReveal(item: item, renderedAuthority: renderedAuthority)
                } label: {
                    Text(AppLanguage.localized( "Got it, practice again"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.adaptiveBorderedProminent)
                .controlSize(.large)
            } else {
                HStack {
                    Button(role: .destructive) {
                        guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                        _ = revealAnswer(item: item, renderedAuthority: renderedAuthority)
                    } label: {
                        Label(AppLanguage.localized( "Show answer"), systemImage: "eye")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.adaptiveBordered)
                    Spacer()
                }
                .padding(.top, 4)
            }

        case .wordBuilder, .typing:
            typingAnswerArea(item: item, renderedAuthority: renderedAuthority)
        }
    }

    /// Lingvist-style inline recall & spelling verification area.
    @ViewBuilder
    private func typingAnswerArea(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> some View {
        if case let .confirmed(word, xp, wasSpellingPractice) = cardPhase {
            Button {
                guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                advanceAfterConfirmed(item: item, confirmedWord: word, wasSpellingPractice: wasSpellingPractice, renderedAuthority: renderedAuthority)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(
                        wasSpellingPractice
                            ? AppLanguage.localized( "Spelling practiced — we'll ask again soon.")
                            : (xp > 0 ? "\(AppLanguage.localized("Correct!")) \(String(format: AppLanguage.localized("+%lld XP"), Int64(xp)))" : AppLanguage.localized("Correct!"))
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    Spacer()
                }
                .padding(14)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.adaptivePlain)
        } else {
            let inputFits = WordGameTypingAdmission.fits(typedAnswer)
            let hasInput = WordGameTypingAdmission.submittedText(typedAnswer) != nil
            VStack(alignment: .leading, spacing: 12) {
                if cardPhase == .revealed {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLanguage.localized( "Type “\(item.buildTarget)” to practice spelling"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        if !lastAttempt.isEmpty {
                            answerDiff(lastAttempt, correct: item.buildTarget)
                                .font(.body.weight(.semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else if !lastAttempt.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(
                            lastAttemptWasNearMiss
                                ? AppLanguage.localized( "Almost! Check the spelling")
                                : AppLanguage.localized( "Not quite — fix the spelling or tap Hint")
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        answerDiff(lastAttempt, correct: item.buildTarget)
                            .font(.title3.weight(.semibold))
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 6) {
                    let placeholder = item.isCollocation
                        ? AppLanguage.localized( "Type the missing phrase")
                        : AppLanguage.localized( "Type the missing word")
                    ZStack(alignment: .leading) {
                        if typedAnswer.isEmpty {
                            Text(placeholder)
                                .font(.title3.weight(.medium))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .allowsHitTesting(false)
                        }
                        NoSuggestionsTextField(placeholder: "", text: Binding(get: { typedAnswer }, set: { value in
                            guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                            typedAnswer = value
                        }), isEnabled: canUseRenderedRoundAction(renderedAuthority, item: item),
                            returnKeyType: .done,
                            focus: Binding(get: { answerFocused }, set: { active in
                                guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                                answerFocused = active
                            }), borderStyle: .none,
                            font: .systemFont(ofSize: textSize24 * settings.fontScale.multiplier, weight: .semibold),
                            accessibilityName: placeholder, onSubmit: {
                                guard WordGameTypingAdmission.submittedText(typedAnswer) != nil else { return }
                                if cardPhase == .revealed {
                                    submitRevealedSpelling(typedAnswer, item: item, renderedAuthority: renderedAuthority)
                                } else {
                                    submitTextAnswer(typedAnswer, item: item, renderedAuthority: renderedAuthority)
                                }
                            })
                            .id(renderedAuthority?.exercise)
                    }
                    .padding(.vertical, 8)

                    Rectangle()
                        .fill(answerFocused ? Color.accentColor : Color.secondary.opacity(0.35))
                        .frame(height: 2)
                        .animation(.easeInOut(duration: 0.15), value: answerFocused)

                    SpecialCharKeyboardBar(targetLanguage: settings.studyMode.partner) { tok in
                        guard canUseRenderedRoundAction(renderedAuthority, item: item),
                              WordGameTypingAdmission.fits(typedAnswer) else { return }
                        typedAnswer += tok
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                    answerFocused = true
                }
                .task(id: renderedAuthority) {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                    answerFocused = true
                }

                if !inputFits {
                    HStack(alignment: .center) {
                        Text(AppLanguage.localized("Please enter a shorter answer."))
                            .font(.caption)
                            .foregroundStyle(AppTheme.textSecondary)
                        Spacer(minLength: 0)
                        Button(AppLanguage.localized("Clear")) {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item),
                                  !WordGameTypingAdmission.fits(typedAnswer) else { return }
                            typedAnswer = ""
                            answerFocused = true
                        }
                        .buttonStyle(.adaptiveBordered)
                    }
                }

                if let progressiveHintText {
                    Text(progressiveHintText)
                        .font(.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if cardPhase == .answering {
                    HStack(spacing: 8) {
                        ForEach(ConfidenceLevel.allCases, id: \.rawValue) { level in
                            let selected = selectedConfidence == level
                            Button {
                                guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                                selectedConfidence = selected ? nil : level
                            } label: {
                                Text(confidenceTitle(level))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(selected ? AppTheme.accentSoft : AppTheme.cardSubtle, in: Capsule())
                                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.textSecondary)
                            }
                            .buttonStyle(.adaptivePlain)
                        }
                        Spacer()
                    }

                    let renderedHint = BasicCategoryHintScope(
                        exerciseID: categoryHintExercise, entryID: item.id, challenge: item.challengeKind,
                        learner: currentCategoryHintLearner
                    )
                    HStack(spacing: 6) {
                        Button(AppLanguage.localized("Free hint (Category)")) {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item), let current = currentItem,
                                  WordGameTypingAdmission.fits(typedAnswer), progressiveHintProgress.canReveal(.category),
                                  renderedHint.canPresent(
                                    current: BasicCategoryHintScope(
                                        exerciseID: categoryHintExercise, entryID: current.id, challenge: current.challengeKind,
                                        learner: currentCategoryHintLearner
                                    ),
                                    roundLearner: categoryHintRoundLearner, viewVisible: categoryHintViewVisible,
                                    loading: isLoading, answering: cardPhase == .answering, roundFinished: roundFinished,
                                    existingHint: progressiveHintText
                                  ) else { return }
                            let clue = ZeroWillpowerEngine.buildProgressiveHint(
                                tier: .category,
                                posLabel: item.card.pos?.label,
                                topic: item.card.topic,
                                contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                targetAnswer: item.buildTarget,
                                localizedPresentation: true
                            )
                            guard !clue.isEmpty, progressiveHintProgress.recordReveal(.category) else { return }
                            usedHint = true
                            progressiveHintText = clue
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(!inputFits || !progressiveHintProgress.canReveal(.category) || !categoryHintViewVisible || isLoading
                                  || categoryHintRoundLearner != renderedHint.learner)

                        Button(AppLanguage.localized("Context clue")) {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item), cardPhase == .answering,
                                  WordGameTypingAdmission.fits(typedAnswer), progressiveHintProgress.canReveal(.collocation) else { return }
                            let clue = ZeroWillpowerEngine.buildProgressiveHint(
                                tier: .collocation,
                                posLabel: item.card.pos?.label,
                                topic: item.card.topic,
                                contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                targetAnswer: item.buildTarget,
                                localizedPresentation: true
                            )
                            guard !clue.isEmpty, progressiveHintProgress.recordReveal(.collocation) else { return }
                            usedHint = true
                            progressiveHintText = clue
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(!inputFits || !progressiveHintProgress.canReveal(.collocation))

                        Button(AppLanguage.localized("First letter")) {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item), cardPhase == .answering,
                                  WordGameTypingAdmission.fits(typedAnswer), progressiveHintProgress.canReveal(.form) else { return }
                            let clue = ZeroWillpowerEngine.buildProgressiveHint(
                                tier: .form,
                                posLabel: item.card.pos?.label,
                                topic: item.card.topic,
                                contextSentence: item.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
                                targetAnswer: item.buildTarget,
                                localizedPresentation: true
                            )
                            guard !clue.isEmpty, progressiveHintProgress.recordReveal(.form) else { return }
                            usedHint = true
                            progressiveHintText = clue
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.adaptiveBordered)
                        .disabled(!inputFits || !progressiveHintProgress.canReveal(.form))
                    }
                }

                if cardPhase == .revealed {
                    mistakeDiagnosisSection(item: item, renderedAuthority: renderedAuthority)
                }

                if WordGameAnswerReportPresentation.showsUnavailable(
                    kind: renderedAuthority?.scope.owner.mount.kind,
                    current: canUseRenderedRoundAction(renderedAuthority, item: item),
                    hasAttempt: !lastAttempt.isEmpty, answering: cardPhase == .answering
                ) {
                    Text(AppLanguage.localized("Answer reporting is unavailable right now."))
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }

                let canHint = inputFits && cardPhase == .answering && WordGameEngine.canUseHint(
                    currentInput: typedAnswer,
                    target: item.buildTarget,
                    hintsUsed: hintsUsedOnCard
                )
                HStack(spacing: 10) {
                    Button {
                        guard canUseRenderedRoundAction(renderedAuthority, item: item), canHint,
                              WordGameTypingAdmission.fits(typedAnswer) else { return }
                        usedHint = true
                        typedAnswer = WordGameEngine.nextHintText(
                            currentInput: typedAnswer,
                            target: item.buildTarget,
                            hintsUsed: hintsUsedOnCard
                        )
                        hintsUsedOnCard += 1
                        answerFocused = true
                    } label: {
                        Label(AppLanguage.localized( "Hint"), systemImage: "lightbulb")
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                    .disabled(!canHint)

                    if inputFits && cardPhase == .answering && !hasInput {
                        Button {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                            _ = revealAnswer(item: item, renderedAuthority: renderedAuthority)
                        } label: {
                            Label(AppLanguage.localized( "Learn the word"), systemImage: "eye")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.large)
                    } else {
                        Button {
                            if cardPhase == .revealed {
                                submitRevealedSpelling(typedAnswer, item: item, renderedAuthority: renderedAuthority)
                            } else {
                                submitTextAnswer(typedAnswer, item: item, renderedAuthority: renderedAuthority)
                            }
                        } label: {
                            Text(AppLanguage.localized( "Check"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .controlSize(.large)
                        .disabled(!hasInput)
                    }
                }

                HStack {
                    if cardPhase == .revealed {
                        Button {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                            requeueAfterReveal(item: item, renderedAuthority: renderedAuthority)
                        } label: {
                            Text(AppLanguage.localized( "Skip & practice later"))
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.adaptiveBorderless)
                    } else if hasInput {
                        Button(role: .destructive) {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                            _ = revealAnswer(item: item, renderedAuthority: renderedAuthority)
                        } label: {
                            Label(AppLanguage.localized( "Show answer"), systemImage: "eye")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.adaptiveBorderless)
                    }

                    Spacer()

                    if inputFits && item.isNewWord && !settings.activeProfile.isChild && cardPhase == .answering && !usedHint && wrongAttemptCountOnCard == 0 {
                        Button {
                            guard canUseRenderedRoundAction(renderedAuthority, item: item) else { return }
                            markAlreadyKnown(item: item, renderedAuthority: renderedAuthority)
                        } label: {
                            Text(AppLanguage.localized( "Already know"))
                                .font(.subheadline)
                        }
                        .buttonStyle(.adaptiveBorderless)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func confidenceTitle(_ level: ConfidenceLevel) -> String {
        switch level {
        case .certain: AppLanguage.localized("Certain")
        case .unsure: AppLanguage.localized("Unsure")
        case .guessed: AppLanguage.localized("Guessed")
        }
    }

    /// Character-level diff: green = right letter, red = wrong or extra letter.
    private func answerDiff(_ typed: String, correct: String) -> Text {
        guard WordGameTypingAdmission.fits(typed), WordGameTypingAdmission.fits(correct) else {
            return Text(AppLanguage.localized("Please enter a shorter answer."))
        }
        // Long but admitted answers retain their full text, without creating
        // thousands of separately concatenated SwiftUI Text nodes.
        guard WordGameTypingAdmission.shouldRenderDetailedDiff(typed, correct: correct) else {
            return Text(verbatim: typed).foregroundColor(.orange)
        }
        let cells = WordGameEngine.diffCharacters(typed: typed, correct: correct)
        var out = Text("")
        for cell in cells {
            out = out + Text(String(cell.char)).foregroundColor(cell.isMatch ? .green : .red)
        }
        return out
    }

    private func roundSummaryView(snapshot: WordGameCommittedRoundSnapshot, scope: WordGameRoundLoadScope) -> some View {
        let shownReceipt = readyRoundActionReceipt
        let shownScope = resolvedRoundLoadScope
        let accuracy = WordGameRoundAccuracy.percent(
            firstTryCorrectCount: firstTryCorrectCount, totalAttempts: totalAttempts
        )
        let summary = WordGameEngine.computeSummary(
            progress: snapshot.progress,
            logs: snapshot.logs,
            dailyGoal: settings.dailyGoal,
            lexiconStats: lexiconStats,
            placementLevel: settings.placementLevel,
            placementBaselineWords: settings.placementBaselineWords
        )
        let acknowledgedRounds = WordGameEngine.checkedCompletedRounds(logs: snapshot.logs)
        let nextSize = WordGameEngine.recommendedRoundSize(
            completedRounds: acknowledgedRounds,
            profileKind: scope.owner.mount.kind
        )
        let isStillWarmUp = WordGameEngine.isStarterWarmUp(completedRounds: acknowledgedRounds)

        return ScrollView {
            VStack(spacing: 20) {
                HStack(spacing: 12) {
                    ProfileAvatarCircle(
                        avatar: settings.activeProfile.avatar,
                        colorHex: settings.activeProfile.colorHex,
                        size: 46,
                        fontSize: 22
                    )
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.yellow)
                }
                .padding(.top, 12)

                Text(AppLanguage.localized( "Round complete, \(settings.activeProfile.localizedDisplayName)!"))
                    .font(.largeTitle.bold())
                    .multilineTextAlignment(.center)

                Text(AppLanguage.localized("What improved today"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)

                if isStillWarmUp && graduatedCount > 0 {
                    Text(AppLanguage.localized( "Great start! Try \(nextSize) cards next to lock in your habit."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if summary != nil {
                    let weeklyHabit = ZeroWillpowerEngine.computeWeeklyHabit(logs: snapshot.logs, goalDays: settings.weeklyGoalDays)
                    Text("\(weeklyHabit.completedDaysThisWeek) of \(weeklyHabit.goalDays) learning days this week")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.success)
                } else {
                    Text(AppLanguage.localized("Saved data unavailable"))
                        .font(.caption).foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    statPill(value: "+\(sessionXp)", label: "XP", color: .blue)
                    statPill(value: accuracy.map { "\($0)%" } ?? "—", label: AppLanguage.localized( "Accuracy"), color: .green)
                    if let summary {
                        statPill(value: "\(summary.currentStreakDays)d", label: AppLanguage.localized( "Streak"), color: .orange)
                    }
                }

                if let summary {
                    HStack(spacing: 10) {
                        Text("\(summary.cefrLevel.rawValue) · \(String(format: "%.1f%%", summary.textRecognitionPercent)) \(AppLanguage.localized( "Text recognized"))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())

                        if summary.todayReviewed >= summary.dailyGoal {
                            Label(AppLanguage.localized( "Daily goal met"), systemImage: "checkmark.circle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                }

                if let record = settings.practiceMilestones, PracticeMilestones.localDay(.now) == record.day {
                    if record.items.count == 50 {
                        Text(AppLanguage.localized("50 items today. Sleep helps memory. Rest or keep practising."))
                            .multilineTextAlignment(.center)
                    }
                    if !dismissedGoal, let target = record.suggestion(now: .now, target: settings.dailyGoal) {
                        Button {
                            guard !dismissedGoal, let shownReceipt, let shownScope, roundFinished,
                                  categoryHintViewVisible, readyRoundActionReceipt == shownReceipt,
                                  activeRoundLoadReceipt == shownReceipt, roundLoadScope == shownScope,
                                  settings.practiceMilestones == record,
                                  record.suggestion(now: .now, target: settings.dailyGoal) == target else { return }
                            dismissedGoal = true
                            settings.dailyGoal = target
                        } label: {
                            Text(String(format: AppLanguage.localized("Change daily goal to %d"), target))
                        }
                        Button(AppLanguage.localized("Keep my goal")) { dismissedGoal = true }
                    }
                }
                if newlyLearnedInRound > 0 {
                    Text("New words started: \(newlyLearnedInRound) · Periodic reviews scheduled automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 10) {
                    if let summary {
                        ShareCardButton(
                            content: .round(
                                xp: sessionXp,
                                accuracy: accuracy,
                                newWords: newlyLearnedInRound,
                                streakDays: summary.currentStreakDays,
                                cefr: summary.cefrLevel.rawValue
                            ),
                            prominent: true
                        )
                    }

                    Button {
                        guard let shownReceipt, let shownScope, roundFinished,
                              readyRoundActionReceipt == shownReceipt, activeRoundLoadReceipt == shownReceipt,
                              roundLoadScope == shownScope else { return }
                        readyRoundActionReceipt = nil
                        Task {
                            guard categoryHintViewVisible, activeRoundLoadReceipt == shownReceipt else { return }
                            await startNewRound(for: shownScope)
                        }
                    } label: {
                        Text(
                            isStillWarmUp
                                ? AppLanguage.localized( "Start \(nextSize)-Card Round →")
                                : AppLanguage.localized( "Play Another Round")
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .controlSize(.large)

                    Button {
                        dismiss()
                    } label: {
                        Text(AppLanguage.localized( "Done"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.adaptiveBordered)
                    .controlSize(.large)
                }
                .padding(.top, 8)
            }
            .padding(24)
        }
    }

    private func statPill(value: String, label: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title2.bold())
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func choiceBackground(choice: String, correct: String) -> Color {
        if pendingMultipleChoice {
            return choice == selectedChoice ? AppTheme.accentSoft : Color.secondary.opacity(0.12)
        }
        if cardPhase == .revealed && choice.caseInsensitiveCompare(correct) == .orderedSame {
            return Color.green.opacity(0.22)
        }
        guard let selectedChoice else { return Color.secondary.opacity(0.12) }
        if choice.caseInsensitiveCompare(correct) == .orderedSame { return Color.green.opacity(0.22) }
        if choice == selectedChoice { return Color.red.opacity(0.22) }
        return Color.secondary.opacity(0.08)
    }

    private func speechSentence(for item: GameRoundItem) -> String? {
        if let full = item.clozePrompt?.fullSentence, !full.isEmpty {
            return full
        }
        return item.buildTarget
    }

    private func speakSentence(for item: GameRoundItem) {
        guard settings.studyMode.partner.speechLocaleIdentifier != nil,
              let text = speechSentence(for: item), !text.isEmpty else { return }
        SpeechSpeaker.shared.speak(text, language: settings.studyMode.partner, rate: settings.avSpeechRate)
    }

    // MARK: - Actions & Persistence

    @MainActor
    private func startNewRound(
        for requestedScope: WordGameRoundLoadScope? = nil,
        retry: WordGameRoundLoadFailure? = nil
    ) async {
        guard localPractice == nil, !Task.isCancelled, categoryHintViewVisible, writeFailure != .saveUnconfirmed,
              pendingCompletion == nil, let scope = roundLoadScope else { return }
        if let requestedScope {
            guard requestedScope == scope else { return }
        } else if retry == nil {
            // No delayed caller may mint authority from the current learner.
            return
        }
        if let retry {
            guard roundLoadFailure?.receipt == retry.receipt,
                  activeRoundLoadReceipt == retry.receipt,
                  roundGeneration == retry.generation,
                  retry.setup.scope == scope else { return }
        }

        // A fetch failure is a Retry state, never evidence of an empty deck.
        let inputs = try? readRoundSnapshot(scope)
        guard !Task.isCancelled, categoryHintViewVisible, roundLoadScope == scope else { return }
        let recordedRounds = inputs?.completedRounds
        let setup: WordGameRoundSetup
        if let retry, retry.setup.readSnapshotSucceeded {
            setup = retry.setup
        } else {
            let size = (acceptedRoundSetups == 0 ? scope.explicitSize : nil)
                ?? WordGameEngine.recommendedRoundSize(
                    completedRounds: recordedRounds,
                    profileKind: scope.owner.mount.kind
                )
            setup = WordGameRoundSetup(
                scope: scope,
                resolvedSize: size,
                rotation: retry?.setup.rotation ?? acceptedRoundSetups,
                preferStarter: scope.starter || recordedRounds == 0,
                readSnapshotSucceeded: inputs != nil
            )
        }

        roundGeneration += 1
        let generation = roundGeneration
        let receipt = UUID()
        activeRoundLoadReceipt = receipt
        readyRoundActionReceipt = nil
        roundRewardID = UUID()
        isLoading = true
        roundLoadFailure = nil
        categoryHintRoundLearner = nil
        roundFinished = false
        committedRoundSnapshot = nil
        graduatedCount = 0
        comboCount = 0
        consecutiveMisses = 0
        sessionXp = 0
        firstTryCorrectCount = 0
        dismissedGoal = false
        totalAttempts = 0
        newlyLearnedInRound = 0
        expectedExistingCardIDs = []
        resetCardInputs()

        guard let repository, let inputs else {
            publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
            return
        }
        let hintRoundLearner = setup.scope.learner
        let mode = hintRoundLearner.studyMode
        let resolvedRoundSize = setup.resolvedSize
        do {
            let loadedStats = try await optionalWordGameRoundRead(or: LexiconStats.fallback) {
                try await repository.lexiconStats()
            }
            guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
            let progressById = inputs.progressByID
            // Unowned global recurring history is held until the scoped memory
            // migration is independently accepted; do not infer it belongs here.
            let focusHeadwords: Set<String> = []
            let pool: [WordCardCandidate]
            let selected: [WordCardCandidate]
            let preferStarter = setup.preferStarter
            let priorityCardIds = setup.scope.priorityCardIds
            var storageMismatch = false
            var rejectionReasons = Set<WordGameStorageRejectionReason>()
            func admitted(_ candidates: [WordCardCandidate]) -> [WordCardCandidate] {
                let eligible = candidates.filter { card in
                    guard card.language == mode.base else {
                        rejectionReasons.insert(.wrongBaseLanguage)
                        return false
                    }
                    guard let requirements = WordGamePriorityStoragePolicy.requirements(
                        source: setup.scope.source, priorityIDs: priorityCardIds,
                        readerBatch: setup.scope.readerBatch, mode: mode,
                        repositoryID: setup.scope.repository, card: card) else {
                        rejectionReasons.insert(.missingRequirements)
                        return false
                    }
                    if let reason = inputs.storageRejectionReason(for: card, requirements: requirements) {
                        rejectionReasons.insert(reason)
                        return false
                    }
                    return true
                }
                if eligible.count != candidates.count { storageMismatch = true }
                return eligible
            }
            if !priorityCardIds.isEmpty {
                let rawPool = try await repository.storedPracticeCandidates(forEntryIds: priorityCardIds, mode: mode)
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                let ordered: [WordCardCandidate]
                if let batch = setup.scope.readerBatch {
                    guard let verified = batch.exactOrderedCandidates(rawPool) else {
                        publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
                        return
                    }
                    ordered = verified
                } else {
                    let grouped = Dictionary(grouping: rawPool, by: \.entryId)
                    guard grouped.values.allSatisfy({ $0.count == 1 }) else {
                        publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
                        return
                    }
                    ordered = priorityCardIds.compactMap { grouped[$0]?.first }
                }
                pool = admitted(ordered)
                if !WordGameRoundReadSnapshot.exactPriorityAdmission(requested: priorityCardIds,
                                                                      ordered: ordered, admitted: pool) {
                    // A priority receipt represents an explicit verified set, not
                    // a license to silently omit or substitute requested words.
                    let detail = rejectionReasons.map(\.rawValue).sorted().joined(separator: ",")
                    WordGameWriteDiagnostic.record(.queueStorageMismatch, detail: detail)
                    publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
                    return
                }
                let offset = pool.isEmpty ? 0 : (setup.rotation * resolvedRoundSize) % pool.count
                selected = Array((pool.dropFirst(offset) + pool.prefix(offset)).prefix(resolvedRoundSize))
            } else {
            switch setup.scope.source {
            case .smartMix:
                let studiedOrSkippedIds = inputs.studiedOrSkippedIDs
                let startOffset = inputs.startOffset
                let frontierPool = try await optionalWordGameRoundRead(or: Optional<[WordCardCandidate]>.none) {
                    try await repository.learningCandidates(
                        topic: nil,
                        mode: mode,
                        startOffset: startOffset,
                        excludingIds: studiedOrSkippedIds,
                        preferCloze: true,
                        limit: 100
                    )
                }
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                let activeIds = inputs.activeIDs(forBaseLanguage: mode.base)
                let activeCandidates = try await optionalWordGameRoundRead(or: Optional<[WordCardCandidate]>.none) {
                    try await repository.storedPracticeCandidates(forEntryIds: activeIds, mode: mode)
                }
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                var seen = Set<Int64>()
                var merged: [WordCardCandidate] = []
                for item in (activeCandidates ?? []) + (frontierPool ?? []) {
                    if seen.insert(item.entryId).inserted {
                        merged.append(item)
                    }
                }
                var eligiblePool = admitted(merged)
                func mix(_ candidates: [WordCardCandidate]) -> [WordCardCandidate] {
                    WordGameEngine.buildRoundQueue(
                        candidates: candidates,
                        progressById: progressById,
                        now: .now,
                        roundSize: resolvedRoundSize,
                        targetMaxFrequency: nil,
                        preferStarterCloze: preferStarter,
                        preferClozeCards: true,
                        priorityHeadwords: focusHeadwords
                    )
                }
                var mixedSelection = mix(eligiblePool)
                if storageMismatch, mixedSelection.count < resolvedRoundSize {
                    // A generic Smart Mix may replenish with other genuinely
                    // new current-pair words. Exclude every occupied numeric
                    // ID (even unresolved or untouched), and the first pool.
                    // Never use this fallback for an explicit Saved/priority,
                    // Reader, topic, exam, due or weak-word selection.
                    let excluded = Set(inputs.progressByID.keys).union(merged.map(\.entryId))
                    let replacement = try await optionalWordGameRoundRead(or: Optional<[WordCardCandidate]>.none) {
                        try await repository.learningCandidates(
                            topic: nil, mode: mode, startOffset: startOffset,
                            excludingIds: excluded, preferCloze: true, limit: 100
                        )
                    }
                    guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                    if let replacement {
                        let exactNew = replacement.filter { !excluded.contains($0.entryId) }
                        var admittedIDs = Set(eligiblePool.map(\.entryId))
                        eligiblePool.append(contentsOf: admitted(exactNew).filter { admittedIDs.insert($0.entryId).inserted })
                        mixedSelection = mix(eligiblePool)
                    }
                }
                pool = eligiblePool
                selected = mixedSelection
                if selected.isEmpty && (frontierPool == nil || activeCandidates == nil) {
                    publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
                    return
                }
            case .dueReviews:
                let activeIds = inputs.activeIDs(forBaseLanguage: mode.base)
                pool = admitted(try await repository.storedPracticeCandidates(forEntryIds: activeIds, mode: mode))
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                selected = WordGameEngine.buildDueRoundQueue(
                    candidates: pool,
                    progressById: progressById,
                    now: .now,
                    roundSize: resolvedRoundSize
                )
            case .weakWords:
                let weakIds = inputs.weakIDs(forBaseLanguage: mode.base)
                pool = admitted(try await repository.storedPracticeCandidates(forEntryIds: weakIds, mode: mode))
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                selected = WordGameEngine.buildWeakRoundQueue(
                    candidates: pool,
                    progressById: progressById,
                    roundSize: resolvedRoundSize
                )
            case .topic(let topic):
                pool = admitted(try await repository.learningCandidates(topic: topic, mode: mode, preferCloze: true, limit: 250))
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                selected = WordGameEngine.buildRoundQueue(
                    candidates: pool,
                    progressById: progressById,
                    now: .now,
                    roundSize: resolvedRoundSize,
                    targetMaxFrequency: nil,
                    preferStarterCloze: preferStarter,
                    preferClozeCards: true,
                    priorityHeadwords: focusHeadwords
                )
            case .examPack(let tag, _):
                pool = admitted(try await repository.examPackCandidates(examTag: tag, mode: mode, limit: 150, canonicalizeToBase: true))
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                selected = WordGameEngine.buildRoundQueue(
                    candidates: pool,
                    progressById: progressById,
                    now: .now,
                    roundSize: resolvedRoundSize,
                    targetMaxFrequency: nil,
                    preferStarterCloze: preferStarter,
                    preferClozeCards: true,
                    priorityHeadwords: focusHeadwords
                )
            case .saved:
                pool = admitted(try await repository.savedPracticeCandidates(inputs.favorites, mode: mode))
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                selected = WordGameEngine.buildRoundQueue(
                    candidates: pool,
                    progressById: progressById,
                    now: .now,
                    roundSize: resolvedRoundSize,
                    targetMaxFrequency: nil,
                    preferStarterCloze: preferStarter,
                    priorityHeadwords: focusHeadwords
                )
            }
            }

            guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
            if storageMismatch {
                if pool.isEmpty {
                    // This is not "no words to practice": stored identities are
                    // currently unresolved. Do not present an ungradable card.
                    let detail = rejectionReasons.map(\.rawValue).sorted().joined(separator: ",")
                    WordGameWriteDiagnostic.record(.queueStorageMismatch, detail: detail)
                    publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
                    return
                }
                WordGameWriteDiagnostic.recordFiltered(reasons: rejectionReasons)
            }
            let distractorPool: [WordCardCandidate]
            if pool.count >= 8 {
                distractorPool = pool
            } else {
                let extra = try await optionalWordGameRoundRead(or: [WordCardCandidate]()) {
                    try await repository.learningCandidates(topic: nil, mode: mode, limit: 150)
                }
                guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
                var seenIds = Set<Int64>()
                distractorPool = (pool + extra).filter { seenIds.insert($0.entryId).inserted }
            }
            let fallbackDistractors = distractorPool
                .map { WordGameEngine.primaryTargetWord($0.preview) }
                .filter { !$0.isEmpty }
            let rawItems = WordGameEngine.makeRoundItems(
                selected: selected,
                allPool: distractorPool,
                fallbackDistractors: fallbackDistractors,
                progressById: progressById,
                studyMode: mode
            )
            let items: [GameRoundItem] = setup.scope.owner.mount.kind == .child
                ? rawItems.map { item in
                    var copy = item
                    if copy.hasUsableMultipleChoices { copy.challengeKind = .multipleChoice }
                    return copy
                }
                : rawItems


            guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
            acceptedRoundSetups += 1
            resolvedRoundLoadScope = setup.scope
            lexiconStats = loadedStats
            queue = items
            expectedExistingCardIDs = Set(items.map { $0.card.entryId }).intersection(inputs.progressByID.keys)
            initialCount = items.count
            cardPresentedAt = .now
            categoryHintRoundLearner = hintRoundLearner
            readyRoundActionReceipt = receipt
            isLoading = false
        } catch is CancellationError {
            return
        } catch {
            publishRoundLoadFailure(generation, receipt: receipt, setup: setup)
        }
    }

    private func ownsRoundLoad(_ generation: Int, receipt: UUID, scope: WordGameRoundLoadScope) -> Bool {
        !Task.isCancelled && categoryHintViewVisible && roundGeneration == generation
            && activeRoundLoadReceipt == receipt && roundLoadScope == scope
    }

    private func publishRoundLoadFailure(_ generation: Int, receipt: UUID, setup: WordGameRoundSetup) {
        guard ownsRoundLoad(generation, receipt: receipt, scope: setup.scope) else { return }
        queue = []
        initialCount = 0
        resolvedRoundLoadScope = setup.scope
        roundLoadFailure = WordGameRoundLoadFailure(generation: generation, receipt: receipt, setup: setup)
        isLoading = false
    }

    private func handleMultipleChoice(_ choice: String, item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase == .answering, selectedChoice == nil, !pendingMultipleChoice else { return }
        mistakeFeedback.retirePresentation()
        selectedChoice = choice
        let isCorrect = choice.caseInsensitiveCompare(item.targetAnswer) == .orderedSame
        if isCorrect {
            // A guess window is an uncommitted selection, not a saved correct answer.
            pendingMultipleChoice = true
            let allowGuessWindow = authority.scope.owner.mount.kind != .child
            pendingMcGuessWindow = allowGuessWindow
            Task {
                try? await Task.sleep(for: .milliseconds(allowGuessWindow ? 850 : 320))
                guard canDispatchDelayedRoundAction(authority),
                      currentItem?.id == item.id, pendingMultipleChoice, selectedChoice == choice,
                      (!allowGuessWindow || pendingMcGuessWindow) else { return }
                pendingMcGuessWindow = false
                completeAnswerImmediate(item: item, authority: authority, isCorrect: true, usedHintOrNearMiss: false)
            }
        } else {
            if !revealAnswer(item: item, renderedAuthority: authority) {
                selectedChoice = nil
            }
        }
    }

    private func submitTextAnswer(_ input: String, item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase == .answering else { return }
        guard let trimmed = WordGameTypingAdmission.submittedText(input) else { return }
        mistakeFeedback.retirePresentation()
        switch WordGameEngine.checkTypedAnswer(input: trimmed, target: item.buildTarget, acceptedAnswers: item.acceptedAnswers) {
        case .exact:
            guard let ack = persistEvaluation(
                item: item, authority: authority,
                isCorrect: true, usedHintOrNearMiss: usedHint || wrongAttemptCountOnCard > 0
            ) else { return }
            KeyboardDismisser.dismiss()
            totalAttempts += 1
            if ack.independentCorrect && item.correctInRound == 0 {
                firstTryCorrectCount += 1
            }
            if !usedHint && wrongAttemptCountOnCard == 0 && !item.hadMistakeInRound {
                consecutiveMisses = 0
            }
            comboCount += 1
            lastAttempt = ""
            lastAttemptWasNearMiss = false
            cardPhase = .confirmed(word: trimmed, xp: ack.xpAwarded, wasSpellingPractice: false)
            speakSentence(for: item)
            scheduleAutoAdvance(for: item, confirmedWord: trimmed, wasSpellingPractice: false, authority: authority)
        case .tajikLetterNearMiss:
            lastAttempt = trimmed
            lastAttemptWasNearMiss = true
            wrongAttemptCountOnCard += 1
            usedHint = true
            answerFocused = true
        case .wrong:
            lastAttempt = trimmed
            lastAttemptWasNearMiss = false
            let nextMistakeCount = wrongAttemptCountOnCard + 1
            if nextMistakeCount >= 2 {
                if revealAnswer(item: item, renderedAuthority: authority) {
                    wrongAttemptCountOnCard = nextMistakeCount
                }
            } else {
                wrongAttemptCountOnCard = nextMistakeCount
                totalAttempts += 1
                comboCount = 0
                answerFocused = true
            }
        }
    }

    private func submitRevealedSpelling(_ input: String, item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase == .revealed, committedEvaluationExercise == authority.exercise else { return }
        guard let trimmed = WordGameTypingAdmission.submittedText(input) else { return }
        mistakeFeedback.retirePresentation()
        if WordGameEngine.checkTypedAnswer(input: trimmed, target: item.buildTarget, acceptedAnswers: item.acceptedAnswers) == .exact {
            KeyboardDismisser.dismiss()
            lastAttempt = ""
            lastAttemptWasNearMiss = false
            cardPhase = .confirmed(word: item.buildTarget, xp: 0, wasSpellingPractice: true)
            speakSentence(for: item)
            scheduleAutoAdvance(for: item, confirmedWord: item.buildTarget, wasSpellingPractice: true, authority: authority)
        } else {
            lastAttempt = trimmed
            answerFocused = true
        }
    }

    private func scheduleAutoAdvance(for item: GameRoundItem, confirmedWord: String, wasSpellingPractice: Bool, authority: WordGameDelayedRoundAuthority) {
        guard canUseRenderedRoundAction(authority, item: item), committedEvaluationExercise == authority.exercise else { return }
        let expectedId = item.id
        Task {
            try? await Task.sleep(for: .milliseconds(1000))
            guard canDispatchDelayedRoundAction(authority),
                  currentItem?.id == expectedId, cardPhase.isFinished else { return }
            advanceAfterConfirmed(item: item, confirmedWord: confirmedWord, wasSpellingPractice: wasSpellingPractice,
                                  renderedAuthority: authority)
        }
    }

    @discardableResult
    private func revealAnswer(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> Bool {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase == .answering, WordGameTypingAdmission.fits(typedAnswer),
              persistEvaluation(item: item, authority: authority, isCorrect: false,
                                usedHintOrNearMiss: false) != nil else { return false }
        totalAttempts += 1
        comboCount = 0
        consecutiveMisses += 1
        mistakeFeedback.retirePresentation()
        cardPhase = .revealed
        // The historical global mistake aggregate has no learner provenance.
        // The actual learner-specific error event was committed with the grade.
        speakSentence(for: item)
        if item.challengeKind == .multipleChoice {
            KeyboardDismisser.dismiss()
        } else {
            typedAnswer = ""
            answerFocused = true
        }
        return true
    }

    private func advanceAfterConfirmed(item: GameRoundItem, confirmedWord: String, wasSpellingPractice: Bool,
                                       renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase.isFinished, committedEvaluationExercise == authority.exercise, !queue.isEmpty else { return }
        var head = queue.removeFirst()
        if wasSpellingPractice {
            head.hadMistakeInRound = true
            head.requiredCorrectInRound = 2
            head.correctInRound = 0
            let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
            queue.insert(head, at: insertAt)
        } else {
            head.correctInRound += 1
            if head.correctInRound < head.requiredCorrectInRound {
                let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
                queue.insert(head, at: insertAt)
            } else {
                graduatedCount += 1
            }
        }
        advanceCommittedQueue(authority)
    }

    private func requeueAfterReveal(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              cardPhase == .revealed, committedEvaluationExercise == authority.exercise, !queue.isEmpty else { return }
        var head = queue.removeFirst()
        head.hadMistakeInRound = true
        head.requiredCorrectInRound = 2
        head.correctInRound = 0
        let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
        queue.insert(head, at: insertAt)
        resetCardInputs()
        cardPresentedAt = .now
    }

    private func completeAnswerImmediate(
        item originalItem: GameRoundItem,
        authority: WordGameDelayedRoundAuthority,
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        ratingOverride: FsrsRating? = nil
    ) {
        guard canUseRenderedRoundAction(authority, item: originalItem),
              cardPhase == .answering, pendingMultipleChoice, !queue.isEmpty else { return }
        var item = originalItem
        if isCorrect {
            if ratingOverride == .hard {
                item.hadMistakeInRound = true
                item.requiredCorrectInRound = max(2, item.requiredCorrectInRound)
            } else {
                item.correctInRound += 1
            }
        }

        guard let ack = persistEvaluation(item: originalItem, authority: authority, isCorrect: isCorrect,
                                usedHintOrNearMiss: usedHintOrNearMiss, ratingOverride: ratingOverride,
                                wasRetriedOverride: item.hadMistakeInRound) else {
            pendingMultipleChoice = false
            pendingMcGuessWindow = false
            selectedChoice = nil
            return
        }
        pendingMultipleChoice = false
        pendingMcGuessWindow = false
        queue.removeFirst()
        totalAttempts += 1
        if ack.independentCorrect && originalItem.correctInRound == 0 {
            firstTryCorrectCount += 1
        }
        if isCorrect {
            comboCount += 1
            if !usedHintOrNearMiss || ratingOverride == .hard { consecutiveMisses = 0 }
            speakSentence(for: item)
        } else {
            comboCount = 0
        }
        if item.correctInRound < item.requiredCorrectInRound {
            let insertAt = WordGameEngine.reinsertIndex(remainingCount: queue.count)
            queue.insert(item, at: insertAt)
        } else {
            graduatedCount += 1
        }
        advanceCommittedQueue(authority)
    }

    private func markAlreadyKnown(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) {
        guard let authority = renderedAuthority, canUseRenderedRoundAction(authority, item: item),
              authority.scope.owner.mount.kind == .adult, cardPhase == .answering,
              item.isNewWord, !usedHint, wrongAttemptCountOnCard == 0, WordGameTypingAdmission.fits(typedAnswer),
              committedEvaluationExercise != authority.exercise, !queue.isEmpty else { return }
        guard let requirements = storageRequirements(authority: authority, card: item.card) else {
            WordGameWriteDiagnostic.record(.storageRequirementsUnavailable)
            writeFailure = .notAttempted
            return
        }
        do {
            try WordGameOwnedWriter.markKnown(
                item.card, now: .now, requireExisting: requirements.existing, requireFavorite: requirements.favorite,
                container: modelContext.container,
                authorize: { canCommitEvaluation(authority, item: item) }
            )
        } catch {
            writeFailure = (error as? WordGameOwnedWriteError) ?? .notAttempted
            return
        }
        expectedExistingCardIDs.insert(item.card.entryId)
        committedEvaluationExercise = authority.exercise
        writeFailure = nil
        queue.removeFirst()
        graduatedCount += 1
        advanceCommittedQueue(authority)
    }

    private func advanceCommittedQueue(_ authority: WordGameDelayedRoundAuthority) {
        resetCardInputs()
        if queue.isEmpty {
            requestRoundCompletion(authority)
        } else {
            cardPresentedAt = .now
        }
    }

    private func skillForItem(_ item: GameRoundItem) -> LearningSkill {
        if item.clozePrompt != nil && item.challengeKind == .typing { return .context }
        if item.challengeKind == .typing || item.challengeKind == .wordBuilder { return .production }
        return .recognition
    }

    private func storageRequirements(authority: WordGameDelayedRoundAuthority, card: WordCardCandidate) -> WordGameStorageRequirements? {
        let scope = authority.scope
        return WordGamePriorityStoragePolicy.requirements(source: scope.source, priorityIDs: scope.priorityCardIds,
                                                  readerBatch: scope.readerBatch, mode: scope.learner.studyMode,
                                                  repositoryID: scope.repository, card: card)?
            .requiringExistingForCaptured(expectedExistingCardIDs.contains(card.entryId))
    }

    private func canCommitEvaluation(_ authority: WordGameDelayedRoundAuthority, item: GameRoundItem) -> Bool {
        guard canUseRenderedRoundAction(authority, item: item),
              committedEvaluationExercise != authority.exercise else {
            WordGameWriteDiagnostic.record(.staleAuthority)
            return false
        }
        guard !modelContext.hasChanges else {
            WordGameWriteDiagnostic.record(.dirtyMountedContext)
            return false
        }
        return true
    }

    private func persistEvaluation(
        item: GameRoundItem,
        authority: WordGameDelayedRoundAuthority,
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        ratingOverride: FsrsRating? = nil,
        wasRetriedOverride: Bool? = nil
    ) -> WordGameGradeACK? {
        guard canUseRenderedRoundAction(authority, item: item), committedEvaluationExercise != authority.exercise,
              WordGameTypingAdmission.fits(typedAnswer), WordGameTypingAdmission.fits(lastAttempt) else { return nil }
        guard let requirements = storageRequirements(authority: authority, card: item.card) else {
            WordGameWriteDiagnostic.record(.storageRequirementsUnavailable)
            writeFailure = .notAttempted
            return nil
        }
        let retried = wasRetriedOverride ?? item.hadMistakeInRound
        let assisted = progressiveHintProgress.assistanceForGrade(isCorrect: isCorrect, existingAssistance: usedHintOrNearMiss)
        let mode: RecallAttemptMode = switch item.challengeKind {
        case .typing: .typedFirstAttemptUnaided
        case .wordBuilder: .wordBuilder
        case .multipleChoice: .multipleChoice
        }
        let evidence = RecallEvidenceClassifier.classify(mode: mode, usedHint: assisted, isRetry: retried)
        let request = WordGameGradeRequest(
            card: item.card, isCorrect: isCorrect,
            usedHintOrNearMiss: assisted || evidence?.kind == .assistedProduction,
            responseMs: elapsedMs(), wasRetriedInRound: retried,
            skill: skillForItem(item), confidence: selectedConfidence,
            isCollocation: (item.clozePrompt?.isCollocation ?? false) || (item.clozePrompt != nil && item.challengeKind == .typing),
            isFormPrompt: item.challengeKind == .typing || item.challengeKind == .wordBuilder,
            ratingOverride: ratingOverride, sessionID: roundSessionId,
            actualText: lastAttempt.isEmpty ? (selectedChoice ?? "") : lastAttempt,
            requireExistingCard: requirements.existing, requireMatchingFavorite: requirements.favorite, now: .now
        )
        do {
            let ack = try WordGameOwnedWriter.grade(request, container: modelContext.container,
                                                    authorize: { canCommitEvaluation(authority, item: item) })
            if isCorrect && ratingOverride != .hard && selectedConfidence != .guessed &&
                item.correctInRound == item.requiredCorrectInRound - 1 {
                settings.recordCompletedItem(id: item.card.entryId, unaided: ack.independentCorrect, at: request.now) {
                    canCommitEvaluation(authority, item: item)
                }
            }
            expectedExistingCardIDs.insert(item.card.entryId)
            committedEvaluationExercise = authority.exercise
            writeFailure = nil
            sessionXp += ack.xpAwarded
            if ack.newlyLearned { newlyLearnedInRound += 1 }
            return ack
        } catch {
            writeFailure = (error as? WordGameOwnedWriteError) ?? .notAttempted
            return nil
        }
    }

    private func currentRoundCompletion(_ authority: WordGameDelayedRoundAuthority) -> Bool {
        localPractice == nil && !Task.isCancelled && categoryHintViewVisible && !roundFinished && writeFailure != .saveUnconfirmed &&
            roundGeneration == authority.generation && activeRoundLoadReceipt == authority.receipt &&
            readyRoundActionReceipt == authority.receipt && roundRewardID == authority.rewardID &&
            resolvedRoundLoadScope == authority.scope && roundLoadScope == authority.scope
    }

    private func requestRoundCompletion(_ authority: WordGameDelayedRoundAuthority) {
        guard currentRoundCompletion(authority), pendingCompletion == nil else { return }
        pendingCompletion = authority
        saveRoundCompletion(authority)
    }

    private func saveRoundCompletion(_ authority: WordGameDelayedRoundAuthority) {
        guard currentRoundCompletion(authority), pendingCompletion == authority else { return }
        do {
            let snapshot = try WordGameOwnedWriter.completeRound(
                now: .now, container: modelContext.container,
                authorize: {
                    guard currentRoundCompletion(authority), pendingCompletion == authority else {
                        WordGameWriteDiagnostic.record(.staleAuthority)
                        return false
                    }
                    guard !modelContext.hasChanges else {
                        WordGameWriteDiagnostic.record(.dirtyMountedContext)
                        return false
                    }
                    return true
                }
            )
            // The previous grade is retained even if this separate bonus fails.
            // Consume the original round reward receipt only after its own save.
            roundRewardID = nil
            pendingCompletion = nil
            writeFailure = nil
            sessionXp += 20
            committedRoundSnapshot = snapshot
            roundFinished = true
        } catch {
            writeFailure = (error as? WordGameOwnedWriteError) ?? .notAttempted
        }
    }

    private func completionPendingView(_ authority: WordGameDelayedRoundAuthority) -> some View {
        VStack(spacing: 12) {
            Text(AppLanguage.localized("Could not save this practice"))
                .foregroundStyle(AppTheme.error)
            if writeFailure == .notAttempted {
                Button(AppLanguage.localized("Save")) {
                    saveRoundCompletion(authority)
                }
                .buttonStyle(.adaptiveBorderedProminent)
            }
            localContinuationButton()
        }
        .padding()
    }

    /// A failure recovery receipt is not a writer receipt. It authorizes a
    /// one-way switch to memory-only practice for the original mounted scope.
    private var failureRecoveryAuthority: WordGameDelayedRoundAuthority? {
        guard localPractice == nil, writeFailure != nil, categoryHintViewVisible,
              scenePhase == .active, !isLoading, !roundFinished, roundLoadFailure == nil,
              let receipt = readyRoundActionReceipt, receipt == activeRoundLoadReceipt,
              let scope = resolvedRoundLoadScope, scope == roundLoadScope,
              let actualOwner = currentMountedOwner,
              ProgressSummaryReceipt.sameOwner(scope.owner.mount, actualOwner),
              let rewardID = roundRewardID else { return nil }
        return .init(generation: roundGeneration, receipt: receipt, scope: scope,
                     exercise: categoryHintExercise, rewardID: rewardID)
    }

    @ViewBuilder
    private func localContinuationButton() -> some View {
        if let authority = failureRecoveryAuthority, let failure = writeFailure {
            Button(AppLanguage.localized("Continue without saving")) {
                guard writeFailure == failure, failureRecoveryAuthority == authority else { return }
                mistakeFeedback.retirePresentation()
                localPractice = WordGameLocalPracticeState(items: queue)
                localPracticeRoute = authority
                localPracticeAnswer = ""
                // Release all durable grade and round bonus receipts. Never
                // repeat an unconfirmed commit, even if its original reply was lost.
                readyRoundActionReceipt = nil
                activeRoundLoadReceipt = nil
                roundRewardID = nil
                pendingCompletion = nil
                categoryHintExercise = UUID()
                committedEvaluationExercise = nil
                pendingMultipleChoice = false
                pendingMcGuessWindow = false
                answerFocused = false
                SpeechSpeaker.shared.stop()
            }
            .buttonStyle(.adaptiveBordered)
            .frame(minHeight: 44)
        }
    }

    private var localPracticeRouteCurrent: Bool {
        guard let route = localPracticeRoute, categoryHintViewVisible,
              scenePhase == .active, roundGeneration == route.generation,
              roundLoadScope == route.scope, let actualOwner = currentMountedOwner,
              ProgressSummaryReceipt.sameOwner(route.scope.owner.mount, actualOwner) else { return false }
        return true
    }

    private func retireLocalPractice() {
        localPracticeRoute = nil
        localPractice?.retire()
        localPracticeAnswer = ""
    }

    @ViewBuilder
    private func localPracticeView(_ practice: WordGameLocalPracticeState) -> some View {
        let localTypingAnchorID = "wordgame-local-typing-anchor"
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(AppLanguage.localized("Practice only — progress not saved"), systemImage: "exclamationmark.circle")
                    .font(.headline)
                    .foregroundStyle(AppTheme.textSecondary)
                Text(AppLanguage.localized("Earlier confirmed progress is kept. No further progress or rewards are recorded."))
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.textSecondary)

                if let item = practice.current, let step = practice.step {
                    AppCard {
                        VStack(alignment: .leading, spacing: 8) {
                            if let prompt = item.clozePrompt {
                                Text(verbatim: prompt.prefix + " ____ " + prompt.suffix)
                                    .font(.title3.weight(.semibold))
                                Text(AppLanguage.localized("Type the missing phrase"))
                                    .font(.caption)
                            } else {
                                Text(verbatim: item.card.headword)
                                    .font(.title3.weight(.semibold))
                                Text(AppLanguage.localized("Type the translation"))
                                    .font(.caption)
                            }
                        }
                        .padding(16)
                    }

                    if let feedback = practice.feedback {
                        if feedback != .revealed {
                            Text(feedback == .correct ? AppLanguage.localized("Correct") : AppLanguage.localized("Incorrect"))
                                .font(.headline)
                        }
                        Text(verbatim: item.buildTarget)
                            .font(.title3.weight(.semibold))
                        Button(AppLanguage.localized("Next")) {
                            if localPractice?.advance(step: step, authorized: localPracticeRouteCurrent) == true {
                                localPracticeAnswer = ""
                            }
                        }
                        .buttonStyle(.adaptiveBorderedProminent)
                        .frame(minHeight: 44)
                    } else {
                        if item.clozePrompt == nil, item.challengeKind == .multipleChoice, item.choices.count >= 2 {
                            ForEach(item.choices, id: \.self) { choice in
                                Button {
                                    _ = localPractice?.answer(choice, step: step, authorized: localPracticeRouteCurrent)
                                } label: {
                                    Text(verbatim: choice)
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                .buttonStyle(.adaptiveBordered)
                            }
                        } else {
                            NoSuggestionsTextField(placeholder: AppLanguage.localized("Type answer…"),
                                text: Binding(get: { localPracticeAnswer }, set: { value in
                                    guard localPracticeRouteCurrent, localPractice?.step == step,
                                          localPractice?.feedback == nil else { return }
                                    localPracticeAnswer = value
                                }), isEnabled: localPracticeRouteCurrent && localPractice?.step == step,
                                returnKeyType: .done, capitalization: .sentences, dismissOnReturn: true,
                                allowEmptyReturn: true, onEditingBegan: {
                                    if localPracticeRouteCurrent, localPractice?.step == step, localPractice?.feedback == nil {
                                        localKeyboardFocusPulse = UUID()
                                    }
                                })
                                .id(step)
                                .frame(minHeight: 44)
                            if !WordGameTypingAdmission.fits(localPracticeAnswer) {
                                HStack {
                                    Text(AppLanguage.localized("Please enter a shorter answer."))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                    Spacer(minLength: 0)
                                    Button(AppLanguage.localized("Clear")) {
                                        guard localPracticeRouteCurrent, localPractice?.step == step,
                                              localPractice?.feedback == nil,
                                              !WordGameTypingAdmission.fits(localPracticeAnswer) else { return }
                                        localPracticeAnswer = ""
                                    }
                                    .buttonStyle(.adaptiveBordered)
                                }
                            }
                            Button(AppLanguage.localized("Check")) {
                                guard WordGameTypingAdmission.submittedText(localPracticeAnswer) != nil else { return }
                                _ = localPractice?.answer(localPracticeAnswer, step: step, authorized: localPracticeRouteCurrent)
                            }
                            .buttonStyle(.adaptiveBorderedProminent)
                            .frame(minHeight: 44)
                            .disabled(WordGameTypingAdmission.submittedText(localPracticeAnswer) == nil)
                        }
                        Button(AppLanguage.localized("Show answer")) {
                            _ = localPractice?.reveal(step: step, authorized: localPracticeRouteCurrent)
                        }
                        .buttonStyle(.adaptiveBordered)
                        .frame(minHeight: 44)
                    }
                } else {
                    // A failed round bonus has no remaining exercise; never
                    // award a synthetic completion or repeat previous grades.
                    Button(AppLanguage.localized("Done")) {
                        guard localPracticeRouteCurrent else { return }
                        retireLocalPractice()
                        dismiss()
                    }
                    .buttonStyle(.adaptiveBorderedProminent)
                    .frame(minHeight: 44)
                }
                Color.clear
                    .frame(height: 1)
                    .id(localTypingAnchorID)
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollAnchorOnKeyboard(proxy: proxy, id: localTypingAnchorID, scope: practice.step?.uuidString ?? "",
            isActive: practice.current != nil && practice.feedback == nil, focusTrigger: localKeyboardFocusPulse?.uuidString,
            stillCurrent: {
                practice.step != nil && localPracticeRouteCurrent &&
                    localPractice?.step == practice.step && localPractice?.feedback == nil
            })
        }
    }

    private func resetCardInputs() {
        typedAnswer = ""
        selectedChoice = nil
        usedHint = false
        hintsUsedOnCard = 0
        cardPhase = .answering
        lastAttempt = ""
        lastAttemptWasNearMiss = false
        wrongAttemptCountOnCard = 0
        progressiveHintText = nil
        progressiveHintProgress = WordGameProgressiveHintProgress()
        categoryHintExercise = UUID()
        mistakeFeedback.retirePresentation()
        pendingMcGuessWindow = false
        pendingMultipleChoice = false
        committedEvaluationExercise = nil
        writeFailure = nil
        showSentenceTranslation = false
        selectedConfidence = nil
    }

    private func currentMistakeFeedbackScope(item: GameRoundItem,
                                             authority: WordGameDelayedRoundAuthority?) -> WordGameMistakeFeedbackScope? {
        guard cardPhase == .revealed, scenePhase == .active, UIApplication.shared.applicationState == .active,
              let authority, canUseRenderedRoundAction(authority, item: item),
              let actualOwner = currentMountedOwner, ProgressSummaryReceipt.sameOwner(authority.scope.owner.mount, actualOwner),
              let savedWordOrigin,
              actualOwner.profileID.utf8.elementsEqual(savedWordOrigin.profileID.utf8),
              actualOwner.profileID.utf8.elementsEqual(settings.activeProfileId.utf8),
              settings.admitsMountedProfileAuthority(actualOwner) else { return nil }
        let attempt = item.challengeKind == .multipleChoice ? (selectedChoice ?? "") : lastAttempt
        guard WordGameTypingAdmission.fits(attempt) else { return nil }
        return .init(revision: mistakeFeedback.revision,
                     roundReceipt: authority.receipt, exercise: authority.exercise, owner: authority.scope.owner,
                     ownerProfileID: .init(actualOwner.profileID), repositoryID: authority.scope.repository,
                     entryID: item.id, challenge: item.challengeKind,
                     attempt: .init(attempt), buildTarget: .init(item.buildTarget),
                     displayedTarget: .init(item.targetAnswer), headword: .init(item.card.headword),
                     preview: .init(item.card.preview), posLabel: item.card.pos.map { .init($0.label) },
                     hintTag: (item.clozePrompt?.hintTag).map(WordGameMistakeText.init),
                     example: (item.clozePrompt?.fullSentence ?? item.card.examplePartner).map(WordGameMistakeText.init),
                     targetLanguage: .init(authority.scope.learner.studyMode.partner.rawValue),
                     presentationLanguage: .init(settings.appLanguage.rawValue),
                     learnerLevel: .init(settings.placementLevel?.rawValue ?? "A2"))
    }

    @ViewBuilder
    private func mistakeDiagnosisSection(item: GameRoundItem, renderedAuthority: WordGameDelayedRoundAuthority?) -> some View {
        if let scope = currentMistakeFeedbackScope(item: item, authority: renderedAuthority) {
            VStack(alignment: .leading, spacing: 8) {
                Button(AppLanguage.localized("Why was this wrong?")) {
                    guard currentMistakeFeedbackScope(item: item, authority: renderedAuthority) == scope else { return }
                    let explanation = WordGameEngine.diagnoseMistake(
                        attempt: scope.attempt.value,
                        target: scope.buildTarget.value,
                        headword: scope.headword.value,
                        preview: scope.preview.value,
                        posLabel: scope.posLabel?.value,
                        hintTag: scope.hintTag?.value,
                        example: scope.example?.value,
                        localizedPresentation: true
                    )
                    let current = currentMistakeFeedbackScope(item: item, authority: renderedAuthority)
                    mistakeFeedback.publishLocal(explanation, scope: scope, current: current)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.adaptiveBorderless)

                if let explanation = mistakeFeedback.explanation(for: scope) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(explanation)
                            .font(.caption)
                            .foregroundStyle(AppTheme.textPrimary)
                        Button(mistakeFeedback.isDraining ? "..." : AppLanguage.localized("Compare my answer offline")) {
                            let current = currentMistakeFeedbackScope(item: item, authority: renderedAuthority)
                            guard let request = mistakeFeedback.begin(scope: scope, current: current) else { return }
                            Task { @MainActor in
                                var response: String?
                                // Always release the matching physical request after its actual
                                // return (or before invocation if the captured route is retired).
                                defer {
                                    let current = currentMistakeFeedbackScope(item: item, authority: renderedAuthority)
                                    mistakeFeedback.finish(request, response: response, current: current,
                                                           cancelled: Task.isCancelled)
                                }
                                guard !Task.isCancelled,
                                      currentMistakeFeedbackScope(item: item, authority: renderedAuthority) == request.scope else { return }
                                let result = await SupabaseSyncClient.shared.offlineStudyFeedback(
                                    action: "explain_mistake",
                                    headword: request.scope.headword.value,
                                    targetLang: request.scope.targetLanguage.value,
                                    baseLang: request.scope.presentationLanguage.value,
                                    pos: request.scope.posLabel?.value,
                                    translations: [request.scope.preview.value],
                                    example: request.scope.example?.value,
                                    learnerLevel: request.scope.learnerLevel.value,
                                    learnerGoal: "everyday",
                                    userInput: request.scope.attempt.value,
                                    compareWith: request.scope.buildTarget.value
                                )
                                response = result.text
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.adaptiveBorderless)
                        .disabled(mistakeFeedback.isDraining)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func elapsedMs() -> Int64 {
        Int64(max(0, Date.now.timeIntervalSince(cardPresentedAt) * 1000))
    }
}

/// Memory-only exercise progression. There is deliberately no writer, XP,
/// reviewed-word count, streak, profile preference or completion dependency.
struct WordGameLocalPracticeState {
    enum Feedback: Equatable { case correct, incorrect, revealed }
    private let items: [GameRoundItem]
    private var index = 0
    private(set) var step: UUID?
    private(set) var feedback: Feedback?

    init(items: [GameRoundItem]) {
        self.items = items
        self.step = items.isEmpty ? nil : UUID()
    }

    var current: GameRoundItem? {
        guard step != nil, items.indices.contains(index) else { return nil }
        return items[index]
    }

    mutating func answer(_ input: String, step expected: UUID, authorized: Bool) -> Bool {
        guard authorized, step == expected, feedback == nil, let item = current,
              let submitted = WordGameTypingAdmission.submittedText(input) else { return false }
        feedback = WordGameEngine.checkTypedAnswer(input: submitted, target: item.buildTarget,
            acceptedAnswers: item.acceptedAnswers) == .exact ? .correct : .incorrect
        return true
    }

    mutating func reveal(step expected: UUID, authorized: Bool) -> Bool {
        guard authorized, step == expected, feedback == nil, current != nil else { return false }
        feedback = .revealed
        return true
    }

    mutating func advance(step expected: UUID, authorized: Bool) -> Bool {
        guard authorized, step == expected, feedback != nil, current != nil else { return false }
        index += 1
        feedback = nil
        step = items.indices.contains(index) ? UUID() : nil
        return true
    }

    mutating func retire() { step = nil; feedback = nil }
}

@MainActor
func optionalWordGameRoundRead<Value>(or fallback: Value, _ read: () async throws -> Value) async throws -> Value {
    do {
        return try await read()
    } catch let cancelled as CancellationError {
        throw cancelled
    } catch {
        return fallback
    }
}
