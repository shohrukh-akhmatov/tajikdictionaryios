import Foundation
import SwiftData

/// Persistence helpers for Weekly Challenges (WEEKLY_CHALLENGES.md §3, §4, §6, §7).
///
/// All operations run on the main actor because they use the per-profile `ModelContext` owned by
/// `SettingsStore` / the SwiftUI environment. The deterministic scoring and codec algorithms stay in
/// `WeeklyChallengeEngine`; this type only stores the result.
@MainActor
enum WeeklyChallengeStore {
    /// Ranked attempts are capped at three per profile per ISO week (spec §3.3).
    static let maxRankedAttempts = 3

    // MARK: - Week record

    /// The record for `weekKey`, when this profile has already played that week.
    static func current(_ context: ModelContext, weekKey: String) -> WeeklyChallengeRecord? {
        let key = weekKey
        return (try? context.fetch(
            FetchDescriptor<WeeklyChallengeRecord>(predicate: #Predicate { $0.weekKey == key })
        ))?.first
    }

    /// Records one sprint completion and returns this week's record.
    ///
    /// - The first three completions are ranked: `attempts` is incremented (capped at 3) and the
    ///   best score/accuracy/streak/weekly XP are kept (equal scores keep the higher accuracy).
    /// - Later completions are unranked practice: they only refresh `lastPlayedAt`, so they can
    ///   neither replace the best result nor increment `attempts` (spec §3.3).
    @discardableResult
    static func record(
        _ context: ModelContext,
        weekKey: String,
        score: Int,
        accuracy: Int,
        streakDays: Int,
        weeklyXp: Int,
        now: Date = .now
    ) -> WeeklyChallengeRecord {
        let record: WeeklyChallengeRecord
        if let existing = current(context, weekKey: weekKey) {
            record = existing
        } else {
            record = WeeklyChallengeRecord(weekKey: weekKey, lastPlayedAt: now)
            context.insert(record)
        }

        let isRankedAttempt = record.attempts < maxRankedAttempts
        if isRankedAttempt {
            record.attempts += 1
            let clampedScore = min(1000, max(0, score))
            let clampedAccuracy = min(100, max(0, accuracy))
            if clampedScore > record.bestScore
                || (clampedScore == record.bestScore && clampedAccuracy > record.bestAccuracy) {
                record.bestScore = clampedScore
                record.bestAccuracy = clampedAccuracy
            }
            record.bestStreakDays = max(record.bestStreakDays, streakDays)
            record.bestWeeklyXp = max(record.bestWeeklyXp, weeklyXp)
        }
        record.lastPlayedAt = now
        try? context.save()
        return record
    }

    // MARK: - Quest rewards

    /// Claims one weekly quest reward exactly once. The caller grants the XP (and, for Steady
    /// Habit, the Streak Shield) in `SettingsStore` only when this returns `true`; the record just
    /// stores the flags so the reward cannot be claimed twice (spec §4).
    @discardableResult
    static func claim(_ context: ModelContext, weekKey: String, quest: WeeklyQuestKind) -> Bool {
        guard let record = current(context, weekKey: weekKey) else { return false }
        switch quest {
        case .sprint:
            guard !record.sprintXpClaimed else { return false }
            record.sprintXpClaimed = true
        case .explorer:
            guard !record.explorerXpClaimed else { return false }
            record.explorerXpClaimed = true
        case .habit:
            guard !record.habitXpClaimed else { return false }
            record.habitXpClaimed = true
            record.shieldGranted = true
        }
        try? context.save()
        return true
    }

    /// Adds bonus XP to today's `DailyStudyLog` row (creating it when needed), so levels and XP UI
    /// include weekly quest rewards without a separate currency (spec §4).
    static func addBonusXp(_ context: ModelContext, xp: Int, now: Date = .now) {
        guard xp != 0 else { return }
        let dateKey = WordGameEngine.dateKey(for: now)
        if let existing = (try? context.fetch(
            FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == dateKey })
        ))?.first {
            existing.xpEarned += xp
        } else {
            context.insert(DailyStudyLog(dateKey: dateKey, xpEarned: xp))
        }
        try? context.save()
    }

    // MARK: - Imported peers

    /// Imported peers, highest weekly score first (ties by accuracy, then sender tag).
    static func peers(_ context: ModelContext) -> [LeaderboardPeerEntry] {
        let all = (try? context.fetch(FetchDescriptor<LeaderboardPeerEntry>())) ?? []
        return all.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.accuracy != rhs.accuracy { return lhs.accuracy > rhs.accuracy }
            return lhs.senderTag < rhs.senderTag
        }
    }

    /// Upserts a peer decoded from a Challenge Code (spec §6.3). Returns `true` when a row was
    /// inserted or replaced.
    ///
    /// A code from the same `senderTag` replaces the stored row only when it belongs to a newer week,
    /// or to the same week with a score greater than or equal to the stored one. Sender tag `0` is
    /// never imported, and names are optional (child profiles never transmit one).
    @discardableResult
    static func importPeer(
        _ context: ModelContext,
        code: ChallengeCodeData,
        weekKey: String,
        weekIndex: Int,
        now: Date = .now
    ) -> Bool {
        guard code.senderTag != 0 else { return false }

        let tag = code.senderTag
        let existing = (try? context.fetch(
            FetchDescriptor<LeaderboardPeerEntry>(predicate: #Predicate { $0.senderTag == tag })
        ))?.first

        let trimmedName = code.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String? = trimmedName.isEmpty ? nil : trimmedName
        let platform = code.platform == .android ? "android" : "ios"

        if let existing {
            let isNewerWeek = weekIndex > existing.weekIndex
            let isSameWeekWithBetterScore = weekIndex == existing.weekIndex && code.score >= existing.score
            guard isNewerWeek || isSameWeekWithBetterScore else { return false }
            existing.name = name
            existing.avatarIndex = code.avatarIndex
            existing.weekKey = weekKey
            existing.weekIndex = weekIndex
            existing.score = code.score
            existing.accuracy = code.accuracy
            existing.streakDays = code.streakDays
            existing.weeklyXp = code.weeklyXp
            existing.platform = platform
            existing.importedAt = now
        } else {
            context.insert(LeaderboardPeerEntry(
                senderTag: code.senderTag,
                name: name,
                avatarIndex: code.avatarIndex,
                weekKey: weekKey,
                weekIndex: weekIndex,
                score: code.score,
                accuracy: code.accuracy,
                streakDays: code.streakDays,
                weeklyXp: code.weeklyXp,
                platform: platform,
                importedAt: now
            ))
        }
        try? context.save()
        return true
    }

    /// Removes every imported peer from this profile's store (peers are never exported).
    static func clearPeers(_ context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<LeaderboardPeerEntry>())) ?? []
        guard !all.isEmpty else { return }
        for peer in all {
            context.delete(peer)
        }
        try? context.save()
    }
}
