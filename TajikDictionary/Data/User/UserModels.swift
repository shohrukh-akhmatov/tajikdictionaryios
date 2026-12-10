import Foundation
import SwiftData

/// Saved/favorite word persisted separately from the read-only dictionary DB.
@Model
final class FavoriteItem {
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
        isSuspended: Bool = false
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
