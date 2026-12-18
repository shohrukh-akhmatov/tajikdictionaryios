import Foundation
import SwiftData

/// Saved/favorite word persisted separately from the read-only dictionary DB.
@Model
final class FavoriteItem {
    var savedPracticeSourceReceipt: String? = nil
    @Attribute(.unique) var entryId: Int64
    var lang: String
    var headword: String
    var preview: String
    var addedAt: Date

    init(entryId: Int64, lang: String, headword: String, preview: String, addedAt: Date = .now) {
        self.entryId = entryId
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.addedAt = addedAt
    }

    var language: Language { Language(rawValue: lang) ?? .tajik }
}

/// Recent lookup persisted separately from the read-only dictionary DB (capped at 200 items).
@Model
final class HistoryItem {
    @Attribute(.unique) var entryId: Int64
    var lang: String
    var headword: String
    var preview: String
    var viewedAt: Date
    var lookupCount: Int = 1

    init(entryId: Int64, lang: String, headword: String, preview: String, viewedAt: Date = .now, lookupCount: Int = 1) {
        self.entryId = entryId
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.viewedAt = viewedAt
        self.lookupCount = lookupCount
    }

    var language: Language { Language(rawValue: lang) ?? .tajik }

    static let maxItems = 200
}

/// SM-2 & Lingvist-style periodic flashcard review state persisted separately from the read-only dictionary DB.
@Model
final class FlashcardProgress {
    var savedPracticeTargetReceipt: String? = nil
    @Attribute(.unique) var entryId: Int64
    var lang: String
    var headword: String
    var preview: String
    var repetitions: Int
    var intervalDays: Int
    var easeFactor: Double
    var nextReviewAt: Date
    var masteryStage: Int = 0
    var stabilityDays: Double = 0
    var lapses: Int = 0
    var lastReviewedAt: Date? = nil
    var isKnownSkipped: Bool = false

    var difficulty: Double = 5.0
    var vocabState: String = "LEARNING"
    var recognitionReps: Int = 0
    var productionReps: Int = 0
    var contextReps: Int = 0
    var listeningReps: Int = 0
    var isSuspended: Bool = false
    var formReps: Int = 0
    var collocationReps: Int = 0
    var calibratedGuesses: Int = 0
    var overconfidentErrors: Int = 0

    init(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        repetitions: Int = 0,
        intervalDays: Int = 0,
        easeFactor: Double = 2.5,
        nextReviewAt: Date = .now,
        masteryStage: Int = 0,
        stabilityDays: Double = 0,
        lapses: Int = 0,
        lastReviewedAt: Date? = nil,
        isKnownSkipped: Bool = false,
        difficulty: Double = 5.0,
        vocabState: String = "LEARNING",
        recognitionReps: Int = 0,
        productionReps: Int = 0,
        contextReps: Int = 0,
        listeningReps: Int = 0,
        isSuspended: Bool = false,
        formReps: Int = 0,
        collocationReps: Int = 0,
        calibratedGuesses: Int = 0,
        overconfidentErrors: Int = 0
    ) {
        self.entryId = entryId
        self.lang = lang
        self.headword = headword
        self.preview = preview
        self.repetitions = repetitions
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.nextReviewAt = nextReviewAt
        self.masteryStage = masteryStage
        self.stabilityDays = stabilityDays
        self.lapses = lapses
        self.lastReviewedAt = lastReviewedAt
        self.isKnownSkipped = isKnownSkipped
        self.difficulty = difficulty
        self.vocabState = vocabState
        self.recognitionReps = recognitionReps
        self.productionReps = productionReps
        self.contextReps = contextReps
        self.listeningReps = listeningReps
        self.isSuspended = isSuspended
        self.formReps = formReps
        self.collocationReps = collocationReps
        self.calibratedGuesses = calibratedGuesses
        self.overconfidentErrors = overconfidentErrors
    }

    @MainActor
    func revokeSavedPracticeTargetReceiptForUnwitnessedMutation() {
        if savedPracticeTargetReceipt != nil {
            savedPracticeTargetReceipt = nil
        }
    }

    var snapshot: WordProgressSnapshot {
        WordProgressSnapshot(
            entryId: entryId,
            masteryStage: masteryStage,
            stabilityDays: stabilityDays,
            repetitions: repetitions,
            lapses: lapses,
            lastReviewedAt: lastReviewedAt,
            nextReviewAt: nextReviewAt,
            isKnownSkipped: isKnownSkipped
        )
    }
}

/// Daily study activity log for streaks, daily goals, study time, and XP progression.
@Model
final class DailyStudyLog {
    @MainActor
    static func forDay(_ key: String, in context: ModelContext) throws -> DailyStudyLog {
        var request = FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key })
        request.fetchLimit = 1
        if let log = try context.fetch(request).first { return log }
        let log = DailyStudyLog(dateKey: key)
        context.insert(log)
        return log
    }

    @Attribute(.unique) var dateKey: String
    var wordsReviewed: Int
    var wordsLearned: Int
    var xpEarned: Int
    var roundsCompleted: Int
    var studySeconds: Int = 0
    var correctReviews: Int = 0

    init(
        dateKey: String,
        wordsReviewed: Int = 0,
        wordsLearned: Int = 0,
        xpEarned: Int = 0,
        roundsCompleted: Int = 0,
        studySeconds: Int = 0,
        correctReviews: Int = 0
    ) {
        self.dateKey = dateKey
        self.wordsReviewed = wordsReviewed
        self.wordsLearned = wordsLearned
        self.xpEarned = xpEarned
        self.roundsCompleted = roundsCompleted
        self.studySeconds = studySeconds
        self.correctReviews = correctReviews
    }

    var snapshot: DailyStudySnapshot {
        DailyStudySnapshot(
            dateKey: dateKey,
            wordsReviewed: wordsReviewed,
            wordsLearned: wordsLearned,
            xpEarned: xpEarned,
            roundsCompleted: roundsCompleted,
            studySeconds: studySeconds,
            correctReviews: correctReviews
        )
    }
}

/// Per-profile weekly challenge state (WEEKLY_CHALLENGES.md §7): one row per ISO week key.
/// Stores the best of at most three ranked attempts plus the once-per-week quest claim flags.
@Model
final class WeeklyChallengeRecord {
    /// ISO week key, e.g. `"2026-W50"` (WEEKLY_CHALLENGES.md §1).
    @Attribute(.unique) var weekKey: String
    var bestScore: Int
    var bestAccuracy: Int
    /// Ranked attempts in this week, clamped to `0...3`.
    var attempts: Int
    var bestStreakDays: Int
    var bestWeeklyXp: Int
    var lastPlayedAt: Date
    var sprintXpClaimed: Bool
    var explorerXpClaimed: Bool
    var habitXpClaimed: Bool
    var shieldGranted: Bool

    init(
        weekKey: String,
        bestScore: Int = 0,
        bestAccuracy: Int = 0,
        attempts: Int = 0,
        bestStreakDays: Int = 0,
        bestWeeklyXp: Int = 0,
        lastPlayedAt: Date = .now,
        sprintXpClaimed: Bool = false,
        explorerXpClaimed: Bool = false,
        habitXpClaimed: Bool = false,
        shieldGranted: Bool = false
    ) {
        self.weekKey = weekKey
        self.bestScore = bestScore
        self.bestAccuracy = bestAccuracy
        self.attempts = attempts
        self.bestStreakDays = bestStreakDays
        self.bestWeeklyXp = bestWeeklyXp
        self.lastPlayedAt = lastPlayedAt
        self.sprintXpClaimed = sprintXpClaimed
        self.explorerXpClaimed = explorerXpClaimed
        self.habitXpClaimed = habitXpClaimed
        self.shieldGranted = shieldGranted
    }
}

/// A weekly challenge peer imported from a Challenge Code (WEEKLY_CHALLENGES.md §6/§7).
/// Other people's data: lives in the profile store but is never included in backups.
@Model
final class LeaderboardPeerEntry {
    /// Stable 24-bit sender tag from the code; keyed per peer so re-imports upsert one row.
    @Attribute(.unique) var senderTag: Int
    /// Display name, or `nil` when the code carried no name (always true for child profiles).
    var name: String?
    var avatarIndex: Int
    var weekKey: String
    var weekIndex: Int
    var score: Int
    var accuracy: Int
    var streakDays: Int
    var weeklyXp: Int
    /// `"ios"` or `"android"` (WEEKLY_CHALLENGES.md §6.1).
    var platform: String
    var importedAt: Date

    init(
        senderTag: Int,
        name: String? = nil,
        avatarIndex: Int = 0,
        weekKey: String = "",
        weekIndex: Int = 0,
        score: Int = 0,
        accuracy: Int = 0,
        streakDays: Int = 0,
        weeklyXp: Int = 0,
        platform: String = "ios",
        importedAt: Date = .now
    ) {
        self.senderTag = senderTag
        self.name = name
        self.avatarIndex = avatarIndex
        self.weekKey = weekKey
        self.weekIndex = weekIndex
        self.score = score
        self.accuracy = accuracy
        self.streakDays = streakDays
        self.weeklyXp = weeklyXp
        self.platform = platform
        self.importedAt = importedAt
    }
}

@Model
final class CoinTransactionRecord {
    @Attribute(.unique) var id: String
    var amount: Int
    var kind: String
    var reason: String
    var status: String
    var createdAt: Date
    var synced: Bool = false

    init(
        id: String = UUID().uuidString,
        amount: Int,
        kind: String,
        reason: String,
        status: String = "credited",
        createdAt: Date = .now,
        synced: Bool = false
    ) {
        self.id = id
        self.amount = amount
        self.kind = kind
        self.reason = reason
        self.status = status
        self.createdAt = createdAt
        self.synced = synced
    }
}

@Model
final class WeeklyHabitRecord {
    @Attribute(.unique) var weekKey: String
    var goalDays: Int
    var completedDays: Int
    var pausedRestUsed: Int = 0

    init(weekKey: String, goalDays: Int = 3, completedDays: Int = 0, pausedRestUsed: Int = 0) {
        self.weekKey = weekKey
        self.goalDays = goalDays
        self.completedDays = completedDays
        self.pausedRestUsed = pausedRestUsed
    }
}

@Model
final class GrammarTopicProgressRecord {
    @Attribute(.unique) var topicId: String
    var unitId: String
    var levelId: String
    var lessonStageMask: Int = 0
    var bestScorePct: Int = 0
    var passed: Bool = false
    var testedOut: Bool = false
    var receptiveMastery: Double = 0.0
    var productiveMastery: Double = 0.0
    var stabilityDays: Double = 0.0
    var difficulty: Double = 5.0
    var repetitions: Int = 0
    var lapses: Int = 0
    var lastReviewedAt: Date? = nil
    var nextReviewAt: Date? = nil
    var weakTargetsJson: String = "[]"
    var updatedAt: Date = Date.now

    init(
        topicId: String,
        unitId: String,
        levelId: String,
        lessonStageMask: Int = 0,
        bestScorePct: Int = 0,
        passed: Bool = false,
        testedOut: Bool = false,
        receptiveMastery: Double = 0.0,
        productiveMastery: Double = 0.0,
        stabilityDays: Double = 0.0,
        difficulty: Double = 5.0,
        repetitions: Int = 0,
        lapses: Int = 0,
        lastReviewedAt: Date? = nil,
        nextReviewAt: Date? = nil,
        weakTargetsJson: String = "[]",
        updatedAt: Date = .now
    ) {
        self.topicId = topicId
        self.unitId = unitId
        self.levelId = levelId
        self.lessonStageMask = lessonStageMask
        self.bestScorePct = bestScorePct
        self.passed = passed
        self.testedOut = testedOut
        self.receptiveMastery = receptiveMastery
        self.productiveMastery = productiveMastery
        self.stabilityDays = stabilityDays
        self.difficulty = difficulty
        self.repetitions = repetitions
        self.lapses = lapses
        self.lastReviewedAt = lastReviewedAt
        self.nextReviewAt = nextReviewAt
        self.weakTargetsJson = weakTargetsJson
        self.updatedAt = updatedAt
    }
}

@Model
final class GrammarTestAttemptRecord {
    @Attribute(.unique) var id: String
    var scope: String
    var targetId: String
    var scorePct: Int
    var correctCount: Int
    var totalCount: Int
    var passed: Bool
    var missedTargetsJson: String = "[]"
    var createdAt: Date = Date.now

    init(
        id: String = UUID().uuidString,
        scope: String,
        targetId: String,
        scorePct: Int,
        correctCount: Int,
        totalCount: Int,
        passed: Bool,
        missedTargetsJson: String = "[]",
        createdAt: Date = .now
    ) {
        self.id = id
        self.scope = scope
        self.targetId = targetId
        self.scorePct = scorePct
        self.correctCount = correctCount
        self.totalCount = totalCount
        self.passed = passed
        self.missedTargetsJson = missedTargetsJson
        self.createdAt = createdAt
    }
}

@Model
final class ErrorEventRecord {
    @Attribute(.unique) var id: String
    var category: String
    var source: String
    var itemId: String
    var sessionId: String
    var expectedText: String
    var actualText: String
    var createdAt: Date = Date.now

    init(
        id: String = UUID().uuidString,
        category: String,
        source: String,
        itemId: String,
        sessionId: String,
        expectedText: String,
        actualText: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.category = category
        self.source = source
        self.itemId = itemId
        self.sessionId = sessionId
        self.expectedText = expectedText
        self.actualText = actualText
        self.createdAt = createdAt
    }
}

@Model
final class ReaderDocumentRecord {
    @Attribute(.unique) var id: String
    var title: String
    var format: String
    var bodyText: String
    var scrollOffset: Int = 0
    var totalTokens: Int = 0
    var knownTokens: Int = 0
    var updatedAt: Date = Date.now

    init(
        id: String = UUID().uuidString,
        title: String,
        format: String,
        bodyText: String,
        scrollOffset: Int = 0,
        totalTokens: Int = 0,
        knownTokens: Int = 0,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.format = format
        self.bodyText = bodyText
        self.scrollOffset = scrollOffset
        self.totalTokens = totalTokens
        self.knownTokens = knownTokens
        self.updatedAt = updatedAt
    }
}

@Model
final class MediaLessonProgressRecord {
    @Attribute(.unique) var lessonId: String
    var seriesId: String
    var lastPositionMs: Int64 = 0
    var blindListenDone: Bool = false
    var comprehensionScorePct: Int = 0
    var completed: Bool = false
    var downloadedBytes: Int64 = 0
    var updatedAt: Date = Date.now

    init(
        lessonId: String,
        seriesId: String,
        lastPositionMs: Int64 = 0,
        blindListenDone: Bool = false,
        comprehensionScorePct: Int = 0,
        completed: Bool = false,
        downloadedBytes: Int64 = 0,
        updatedAt: Date = .now
    ) {
        self.lessonId = lessonId
        self.seriesId = seriesId
        self.lastPositionMs = lastPositionMs
        self.blindListenDone = blindListenDone
        self.comprehensionScorePct = comprehensionScorePct
        self.completed = completed
        self.downloadedBytes = downloadedBytes
        self.updatedAt = updatedAt
    }
}

@Model
final class ChunkCardRecord {
    @Attribute(.unique) var id: String
    var phrase: String
    var normalizedKey: String
    var baseEntryId: Int64?
    var contextSentence: String = ""
    var translationL1: String = ""
    var sourceType: String = "graded_reader"
    var sourceId: String = ""
    var vocabState: String = "LEARNING"
    var stabilityDays: Double = 0.0
    var difficulty: Double = 5.0
    var dueAt: Date = Date.now
    var reps: Int = 0
    var lapses: Int = 0
    var lastReviewedAt: Date? = nil
    var createdAt: Date = Date.now

    init(
        id: String = UUID().uuidString,
        phrase: String,
        normalizedKey: String,
        baseEntryId: Int64? = nil,
        contextSentence: String = "",
        translationL1: String = "",
        sourceType: String = "graded_reader",
        sourceId: String = "",
        vocabState: String = "LEARNING",
        stabilityDays: Double = 0.25,
        difficulty: Double = 5.0,
        dueAt: Date = .now,
        reps: Int = 0,
        lapses: Int = 0,
        lastReviewedAt: Date? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.phrase = phrase
        self.normalizedKey = normalizedKey
        self.baseEntryId = baseEntryId
        self.contextSentence = contextSentence
        self.translationL1 = translationL1
        self.sourceType = sourceType
        self.sourceId = sourceId
        self.vocabState = vocabState
        self.stabilityDays = stabilityDays
        self.difficulty = difficulty
        self.dueAt = dueAt
        self.reps = reps
        self.lapses = lapses
        self.lastReviewedAt = lastReviewedAt
        self.createdAt = createdAt
    }
}

@Model
final class GradedStoryProgressRecord {
    @Attribute(.unique) var storyId: String
    var completed: Bool = false
    var comprehensionScore: Int = 0
    var lastReadAt: Date = Date.now
    var audioDownloaded: Bool = false

    init(
        storyId: String,
        completed: Bool = false,
        comprehensionScore: Int = 0,
        lastReadAt: Date = .now,
        audioDownloaded: Bool = false
    ) {
        self.storyId = storyId
        self.completed = completed
        self.comprehensionScore = comprehensionScore
        self.lastReadAt = lastReadAt
        self.audioDownloaded = audioDownloaded
    }
}
