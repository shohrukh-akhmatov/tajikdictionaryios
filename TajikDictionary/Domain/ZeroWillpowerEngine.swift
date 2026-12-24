import Foundation

enum RoutineAnchor: String, CaseIterable, Codable, Sendable {
    case morningTea = "morning_tea"
    case commute = "commute"
    case lunch = "lunch"
    case evening = "evening"

    var defaultHour: Int {
        switch self {
        case .morningTea: return 8
        case .commute: return 9
        case .lunch: return 13
        case .evening: return 20
        }
    }

    var defaultMinute: Int {
        self == .morningTea ? 30 : 0
    }
}

enum NotificationCadence: String, Codable, Sendable {
    case daily = "daily"
    case everyTwoDays = "every_two_days"
    case weeklySummary = "weekly_summary"

    var intervalDays: Int {
        switch self {
        case .daily: return 1
        case .everyTwoDays: return 2
        case .weeklySummary: return 7
        }
    }
}

enum ProgressiveHintTier: Int, Sendable {
    case category = 1
    case collocation = 2
    case form = 3

    var coinCost: Int {
        0
    }
}

struct WeeklyHabitProgress: Equatable, Sendable {
    let weekKey: String
    let goalDays: Int
    let completedDaysThisWeek: Int
    let weeklyStreakWeeks: Int
    let isPausedThisWeek: Bool
    let restWeeksRemainingQuarter: Int

    var fraction: Double {
        min(1.0, max(0.0, Double(completedDaysThisWeek) / Double(max(1, goalDays))))
    }

    var goalMetThisWeek: Bool {
        completedDaysThisWeek >= goalDays
    }
}

struct ComebackPlan: Equatable, Sendable {
    let daysAway: Int
    let retainedPercentEstimate: Int
    let cardIds: [Int64]
}

struct RealWorldMilestone: Identifiable, Equatable, Sendable {
    let id: String
    let titleKey: String
    let targetKnownWords: Int
    let currentKnownWords: Int
    let unlocked: Bool

    var progress: Double {
        min(1.0, max(0.0, Double(currentKnownWords) / Double(max(1, targetKnownWords))))
    }
}

struct SkillBreakdown: Equatable, Sendable {
    let recognitionCount: Int
    let recallAndContextCount: Int
    let productionCount: Int
    let listeningCount: Int
    let knownCount: Int
}

struct HonestLearnerWordRow: Equatable, Sendable {
    let entryId: Int64
    let lang: String
    let headword: String
    let isSuspended: Bool
    let isKnownSkipped: Bool
    let masteryStage: Int
    let repetitions: Int
    let lastReviewedAt: Date?
}

struct HonestLearnerCounts: Equatable, Sendable {
    let known: Int
    let mastered: Int
    let appLearned: Int
}

/// Pure domain logic matching Android `ZeroWillpowerEngine.kt`.
enum ZeroWillpowerEngine {
    static let defaultWeeklyGoalDays = 3
    static let defaultDailyDueCap = 25
    static let maxVisibleDueCap = 50
    static let post50RestThreshold = 50
    static let comebackThresholdDays = 3
    static let restWeeksPerQuarter = 2
    static let quietStartHour = 22
    static let quietEndHour = 8

    static func shouldShowPost50RestCue(todayReviewed: Int) -> Bool {
        todayReviewed >= post50RestThreshold
    }

    static func honestWeeklyDenominator(goalDays: Int) -> Int {
        max(1, min(7, goalDays))
    }

    static func cappedDueCount(rawDueCount: Int, dailyGoal: Int, isComebackMode: Bool) -> Int {
        let cap = effectiveDueCap(dailyGoal: dailyGoal, isComebackMode: isComebackMode)
        return min(max(0, rawDueCount), cap)
    }

    static func todayReviewedCount(logs: [DailyStudySnapshot], now: Date = .now) -> Int {
        let key = WordGameEngine.dateKey(for: now)
        return max(0, logs.first(where: { $0.dateKey == key })?.wordsReviewed ?? 0)
    }

    /// Profile-local app states only. Deduplicates by `entryId`, excludes invalid/suspended rows,
    /// and never invents CEFR levels or percentage baselines.
    static func honestLearnerCounts(rows: [HonestLearnerWordRow]) -> HonestLearnerCounts {
        let eligible = rows.filter {
            $0.entryId > 0
                && Language(rawValue: $0.lang) != nil
                && !$0.headword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.isSuspended
        }
        let byID = Dictionary(grouping: eligible, by: \.entryId)
        var known = 0
        var mastered = 0
        var appLearned = 0
        for group in byID.values {
            if group.contains(where: { $0.isKnownSkipped }) {
                known += 1
            } else {
                if group.contains(where: { $0.masteryStage >= 4 && $0.lastReviewedAt != nil }) {
                    mastered += 1
                }
                if group.contains(where: { $0.lastReviewedAt != nil && ($0.repetitions > 0 || $0.masteryStage >= 1) }) {
                    appLearned += 1
                }
            }
        }
        return HonestLearnerCounts(known: known, mastered: mastered, appLearned: appLearned)
    }

    static func isoWeekKey(for date: Date = .now) -> String {
        let cal = Calendar(identifier: .iso8601)
        let year = cal.component(.yearForWeekOfYear, from: date)
        let week = cal.component(.weekOfYear, from: date)
        return String(format: "%04d-W%02d", year, week)
    }

    static func computeWeeklyHabit(
        logs: [DailyStudySnapshot],
        goalDays: Int = defaultWeeklyGoalDays,
        today: Date = .now
    ) -> WeeklyHabitProgress {
        let safeGoal = max(1, min(7, goalDays))
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"

        let activeDates: [Date] = logs
            .filter { $0.wordsReviewed > 0 || $0.roundsCompleted > 0 }
            .compactMap { formatter.date(from: $0.dateKey) }

        let activeDayKeys = Set(activeDates.map { formatter.string(from: $0) })
        let startOfWeek = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let todayEnd = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: today)) ?? today

        let thisWeekDays = Set(activeDates.filter { $0 >= startOfWeek && $0 < todayEnd }.map { formatter.string(from: $0) }).count

        var daysByWeek: [String: Set<String>] = [:]
        for d in activeDates {
            let wk = isoWeekKey(for: d)
            daysByWeek[wk, default: []].insert(formatter.string(from: d))
        }

        let earliestWeekStart = activeDates.min().flatMap { cal.dateInterval(of: .weekOfYear, for: $0)?.start }
        var streakWeeks = thisWeekDays >= safeGoal ? 1 : 0
        var restUsed = 0
        var pausedThisWeek = false

        for offset in 1...52 {
            guard let earliestWeekStart,
                  let pastWeekDate = cal.date(byAdding: .weekOfYear, value: -offset, to: startOfWeek),
                  pastWeekDate >= earliestWeekStart else { break }
            let wk = isoWeekKey(for: pastWeekDate)
            let cnt = daysByWeek[wk]?.count ?? 0
            if cnt >= safeGoal {
                streakWeeks += 1
            } else if offset <= 13 && restUsed < restWeeksPerQuarter {
                restUsed += 1
                if offset == 1 { pausedThisWeek = true }
            } else {
                break
            }
        }
        _ = activeDayKeys

        return WeeklyHabitProgress(
            weekKey: isoWeekKey(for: today),
            goalDays: safeGoal,
            completedDaysThisWeek: thisWeekDays,
            weeklyStreakWeeks: streakWeeks,
            isPausedThisWeek: pausedThisWeek && thisWeekDays == 0,
            restWeeksRemainingQuarter: max(0, restWeeksPerQuarter - restUsed)
        )
    }

    static func buildComebackPlan(
        cards: [WordProgressSnapshot],
        logs: [DailyStudySnapshot],
        now: Date = .now
    ) -> ComebackPlan? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"

        guard let latestDate = logs.filter({ $0.wordsReviewed > 0 })
            .compactMap({ formatter.date(from: $0.dateKey) })
            .max() else {
            return nil
        }

        let cal = Calendar.current
        let daysAway = cal.dateComponents([.day], from: cal.startOfDay(for: latestDate), to: cal.startOfDay(for: now)).day ?? 0
        guard daysAway >= comebackThresholdDays else { return nil }

        let active = cards.filter { !$0.isKnownSkipped }
        if active.isEmpty {
            return ComebackPlan(daysAway: daysAway, retainedPercentEstimate: 85, cardIds: [])
        }

        let retentions: [(WordProgressSnapshot, Double)] = active.map { snap in
            let last = snap.lastReviewedAt ?? now
            let elapsed = max(0.0, now.timeIntervalSince(last) / FsrsScheduler.daySeconds)
            let r = FsrsScheduler.retrievability(stabilityDays: max(1.0, snap.stabilityDays), elapsedDays: elapsed)
            return (snap, r)
        }
        let avgPct = Int((retentions.map(\.1).reduce(0, +) / Double(retentions.count) * 100.0).rounded())
        let clampedPct = max(55, min(99, avgPct))

        let easyWins = retentions.sorted { $0.1 > $1.1 }.prefix(5).map { $0.0.entryId }
        let easySet = Set(easyWins)
        let dueReviews = retentions
            .filter { $0.0.nextReviewAt <= now && !easySet.contains($0.0.entryId) }
            .sorted { $0.1 < $1.1 }
            .prefix(2)
            .map { $0.0.entryId }

        var combined = easyWins
        for id in dueReviews where !combined.contains(id) { combined.append(id) }
        return ComebackPlan(daysAway: daysAway, retainedPercentEstimate: clampedPct, cardIds: Array(combined.prefix(7)))
    }

    /// Cap the suggested due queue without preventing a learner from choosing extra practice.
    static func effectiveDueCap(dailyGoal: Int, isComebackMode: Bool) -> Int {
        isComebackMode ? 7 : min(maxVisibleDueCap, max(defaultDailyDueCap, dailyGoal))
    }

    /// Today suggestions use the current learner's cards, study log and target.
    static func capVisibleDueQueue(
        cards: [WordProgressSnapshot],
        logs: [DailyStudySnapshot],
        dailyGoal: Int,
        now: Date = .now
    ) -> [WordProgressSnapshot] {
        let isComebackMode = buildComebackPlan(cards: cards, logs: logs, now: now) != nil
        let cap = effectiveDueCap(dailyGoal: dailyGoal, isComebackMode: isComebackMode)
        return capVisibleDueQueue(cards: cards, now: now, cap: cap)
    }

    static func capVisibleDueQueue(
        cards: [WordProgressSnapshot],
        now: Date = .now,
        cap: Int = defaultDailyDueCap
    ) -> [WordProgressSnapshot] {
        let safeCap = max(1, cap)
        return Array(
            cards
                .filter { !$0.isKnownSkipped && $0.nextReviewAt <= now }
                .sorted { a, b in
                    let eA = max(0.0, now.timeIntervalSince(a.lastReviewedAt ?? now.addingTimeInterval(-FsrsScheduler.daySeconds)) / FsrsScheduler.daySeconds)
                    let eB = max(0.0, now.timeIntervalSince(b.lastReviewedAt ?? now.addingTimeInterval(-FsrsScheduler.daySeconds)) / FsrsScheduler.daySeconds)
                    let rA = FsrsScheduler.retrievability(stabilityDays: max(0.5, a.stabilityDays), elapsedDays: eA)
                    let rB = FsrsScheduler.retrievability(stabilityDays: max(0.5, b.stabilityDays), elapsedDays: eB)
                    return rA < rB
                }
                .prefix(safeCap)
        )
    }

    static func autoCaptureCandidateIds(
        lookupCountsByEntryId: [Int64: Int],
        existingFlashcardIds: Set<Int64>,
        autoLearnAll: Bool = false,
        limit: Int = 10
    ) -> [Int64] {
        let threshold = autoLearnAll ? 1 : 2
        return Array(
            lookupCountsByEntryId
                .filter { $0.value >= threshold && !existingFlashcardIds.contains($0.key) }
                .sorted { $0.value > $1.value }
                .prefix(limit)
                .map(\.key)
        )
    }

    static func buildProgressiveHint(
        tier: ProgressiveHintTier,
        posLabel: String?,
        topic: String?,
        contextSentence: String?,
        targetAnswer: String,
        localizedPresentation: Bool = false
    ) -> String {
        switch tier {
        case .category:
            let parts = [posLabel, topic].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return parts.isEmpty ? (localizedPresentation ? AppLanguage.localized("Core vocabulary") : "Core vocabulary") : parts.joined(separator: " · ")
        case .collocation:
            if let ctx = contextSentence, !ctx.isEmpty { return ctx }
            return localizedPresentation ? AppLanguage.localized("Think of a \(targetAnswer.count)-letter word that fits naturally here.") : "Think of a \(targetAnswer.count)-letter word that fits naturally here."
        case .form:
            let clean = targetAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = clean.first else { return "" }
            let dots = String(repeating: "·", count: max(1, clean.count - 1))
            return "\(first)\(dots) (\(clean.count))"
        }
    }

    static func realWorldMilestones(estimatedKnownWords: Int) -> [RealWorldMilestone] {
        [
            RealWorldMilestone(id: "greetings", titleKey: "milestone_greetings", targetKnownWords: 100, currentKnownWords: estimatedKnownWords, unlocked: estimatedKnownWords >= 100),
            RealWorldMilestone(id: "cafe", titleKey: "milestone_cafe", targetKnownWords: 350, currentKnownWords: estimatedKnownWords, unlocked: estimatedKnownWords >= 350),
            RealWorldMilestone(id: "travel", titleKey: "milestone_travel", targetKnownWords: 800, currentKnownWords: estimatedKnownWords, unlocked: estimatedKnownWords >= 800),
            RealWorldMilestone(id: "work", titleKey: "milestone_work", targetKnownWords: 1600, currentKnownWords: estimatedKnownWords, unlocked: estimatedKnownWords >= 1600),
            RealWorldMilestone(id: "media", titleKey: "milestone_media", targetKnownWords: 3000, currentKnownWords: estimatedKnownWords, unlocked: estimatedKnownWords >= 3000),
        ]
    }

    static func nextNotificationCadence(
        current: NotificationCadence,
        ignoredStreakCount: Int,
        hadPositiveEngagement: BooleanAlias = false
    ) -> NotificationCadence {
        if hadPositiveEngagement { return .daily }
        if ignoredStreakCount >= 7 { return .weeklySummary }
        if ignoredStreakCount >= 3 { return .everyTwoDays }
        return current
    }

    static func isQuietHour(_ hourOfDay: Int) -> Bool {
        hourOfDay >= quietStartHour || hourOfDay < quietEndHour
    }

    struct ErrorEventSnapshot: Sendable {
        let category: String
        let source: String
        let itemId: String
        let createdAt: Date
    }

    struct RecurringErrorRemediation: Identifiable, Equatable, Sendable {
        let id: String
        let category: String
        let count: Int
        let title: String
        let grammarTopicId: String?
        let isVocab: Bool
    }

    /// Aggregates repeated mistakes inside a rolling window so TodayView can trigger targeted remediation.
    static func detectRecurringErrorPatterns(
        events: [ErrorEventSnapshot],
        threshold: Int = 4,
        windowDays: Int = 14,
        now: Date = .now
    ) -> [RecurringErrorRemediation] {
        let cutoff = now.addingTimeInterval(-Double(max(1, windowDays)) * FsrsScheduler.daySeconds)
        var countsByCategory: [String: Int] = [:]
        for event in events where event.createdAt >= cutoff {
            let cleanCat = event.category.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanCat.isEmpty else { continue }
            countsByCategory[cleanCat, default: 0] += 1
        }

        let safeThreshold = max(1, threshold)
        return countsByCategory
            .filter { $0.value >= safeThreshold }
            .map { cat, count in
                var topicId: String?
                var isVocab = false
                let title: String
                if cat.hasPrefix("grammar:") {
                    let parts = cat.split(separator: ":").map(String.init)
                    topicId = parts.last
                    title = "Recurring Grammar Slip (\(topicId ?? "Review"))"
                } else if cat.hasPrefix("writing:") {
                    topicId = String(cat.dropFirst("writing:".count))
                    title = "Writing Habit Fix (\(topicId ?? "Grammar"))"
                } else if cat.hasPrefix("pronunciation:") {
                    title = "Listening & Phonetic Drill (\(String(cat.dropFirst("pronunciation:".count))))"
                } else {
                    isVocab = true
                    title = "Recurring Vocabulary Lapses"
                }
                return RecurringErrorRemediation(
                    id: cat,
                    category: cat,
                    count: count,
                    title: title,
                    grammarTopicId: topicId,
                    isVocab: isVocab
                )
            }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.category < rhs.category
            }
    }
}

typealias BooleanAlias = Bool
