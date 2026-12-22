import Foundation
import Observation
import SwiftData
import SwiftUI

enum ThemeSetting: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return AppLanguage.localized( "System")
        case .light: return AppLanguage.localized( "Light")
        case .dark: return AppLanguage.localized( "Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum FontScaleSetting: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return AppLanguage.localized( "Small")
        case .medium: return AppLanguage.localized( "Medium")
        case .large: return AppLanguage.localized( "Large")
        }
    }

    var multiplier: CGFloat {
        switch self {
        case .small: return 0.9
        case .medium: return 1.0
        case .large: return 1.2
        }
    }
}

enum ImmersionMode: String, CaseIterable, Identifiable {
    case support, bridge, immersion
    var id: String { rawValue }
    var title: String {
        switch self {
        case .support: return "Full Support (L1 + L2)"
        case .bridge: return "Bridge Mode (50% L2)"
        case .immersion: return "Full Immersion (100% L2)"
        }
    }
}

@MainActor
@Observable
final class SettingsStore {
    private let defaults: UserDefaults
    let preOpenInventory: PreOpenStorageInventory
    private var containersByProfile: [String: ModelContainer] = [:]
    private var isReloadingProfileSettings = false

    private enum Keys {
        static let mode = "dictionary_mode"
        static let studyMode = "study_mode"
        static let appLanguage = "app_language"
        static let theme = "appearance_theme"
        static let speechRate = "speech_rate"
        static let fontScale = "font_scale"
        static let dailyGoal = "daily_goal"
        static let placementLevel = "placement_level"
        static let placementCeilingFreq = "placement_ceiling_freq"
        static let placementBaselineWords = "placement_baseline_words"
        static let hasCompletedPlacement = "has_completed_placement"
        static let hasCompletedOnboarding = "has_completed_onboarding"

        // Multi-user profile registry keys
        static let profilesData = "profiles_json_v1"
        static let activeProfileId = "active_profile_id"
        static let profileStatsData = "profile_stats_json_v1"
        static let askWhoIsLearning = "ask_who_is_learning"
        static let lastProfileSwitchEpoch = "last_profile_switch_epoch"

        /// Any of these present means the app was used before onboarding existed.
        static let legacyUsageMarkers = [mode, theme, speechRate, fontScale, dailyGoal, hasCompletedPlacement]

        static func studyMode(for profileId: String) -> String { "study_mode_\(profileId)" }
        static func dailyGoal(for profileId: String) -> String { "daily_goal_\(profileId)" }
        static func placementLevel(for profileId: String) -> String { "placement_level_\(profileId)" }
        static func placementCeilingFreq(for profileId: String) -> String { "placement_ceiling_freq_\(profileId)" }
        static func placementBaselineWords(for profileId: String) -> String { "placement_baseline_words_\(profileId)" }
        static func hasCompletedPlacement(for profileId: String) -> String { "has_completed_placement_\(profileId)" }
        static func placementLevel(for profileId: String, mode: DictionaryMode) -> String { "placement_level_\(profileId)_\(mode.rawValue)" }
        static func placementCeilingFreq(for profileId: String, mode: DictionaryMode) -> String { "placement_ceiling_freq_\(profileId)_\(mode.rawValue)" }
        static func placementBaselineWords(for profileId: String, mode: DictionaryMode) -> String { "placement_baseline_words_\(profileId)_\(mode.rawValue)" }
        static func hasCompletedPlacement(for profileId: String, mode: DictionaryMode) -> String { "has_completed_placement_\(profileId)_\(mode.rawValue)" }
        static func diagnosticGrammarLevel(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_grammar_level_\(profileId)_\(mode.rawValue)" }
        static func diagnosticVocabLevel(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_vocab_level_\(profileId)_\(mode.rawValue)" }
        static func diagnosticListeningLevel(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_listening_level_\(profileId)_\(mode.rawValue)" }
        static func diagnosticIeltsHigh(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_ielts_high_\(profileId)_\(mode.rawValue)" }
        static func diagnosticTestedOutGrammarUnitIds(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_tested_out_grammar_unit_ids_\(profileId)_\(mode.rawValue)" }
        static func diagnosticWeakGrammarUnitIds(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_weak_grammar_unit_ids_\(profileId)_\(mode.rawValue)" }
        static func diagnosticVocabFloorRank(for profileId: String, mode: DictionaryMode) -> String { "diagnostic_vocab_floor_rank_\(profileId)_\(mode.rawValue)" }
        static func senderTag(for profileId: String) -> String { "sender_tag_\(profileId)" }
        static func showNameOnShareCards(for profileId: String) -> String { "show_name_on_share_cards_\(profileId)" }
        static func streakShieldsAvailable(for profileId: String) -> String { "streak_shields_available_\(profileId)" }
        static func recentGrammarFsrsItemIds(for profileId: String) -> String { "recent_grammar_fsrs_items_\(profileId)" }

        // ZABONOMUZ v2 keys
        static let installId = "install_id_v2"
        static let installTimestampEpoch = "install_timestamp_epoch_v2"
        static let weeklyGoalDays = "weekly_goal_days_v2"
        static let routineAnchor = "routine_anchor_v2"
        static let notificationsEnabled = "notifications_enabled_v2"
        static let notificationCadence = "notification_cadence_v2"
        static let ignoredNotifCount = "ignored_notif_count_v2"
        static let lockScreenPrivate = "lock_screen_private_v2"
        static let autoLearnAllLookups = "auto_learn_all_lookups_v2"
        static let aiMemoryEnabled = "ai_memory_enabled_v2"
        static let learnerGoalTag = "learner_goal_tag_v2"
        static let adFreeUntilEpoch = "ad_free_until_epoch_v2"
        static let referralCode = "referral_code_v2"
        static let referredByCode = "referred_by_code_v2"
        static let referralPromptCount = "referral_prompt_count_v2"
        static let syncCode = "sync_code_v2"
        static let sprinterExamTag = "sprinter_exam_tag_v2"
        static let sprinterTargetEpochDay = "sprinter_target_epoch_day_v2"
        static let analyticsOptIn = "analytics_opt_in_v2"
        static let trialStartEpoch = "trial_start_epoch_v2"
        static let ifThenPlan = "if_then_plan_v2"
        static let recurringMistakes = "recurring_mistakes_v2"
        static let duelSessionSecret = "duel_session_secret_v1"
        static let remoteConfigCacheJson = "remote_config_cache_json_v1"
        static let remoteConfigFetchedAtEpoch = "remote_config_fetched_at_epoch_v1"
        static let lastSyncedBuddySig = "last_synced_buddy_sig_v1"
        static let duelLeagueOptOut = "duel_league_opt_out_v1"
        static func deletedFavoriteIds(for profileId: String) -> String { "deleted_fav_ids_\(profileId)" }
    }

    // MARK: - ZABONOMUZ v2 Settings & Zero-Willpower State

    var installId: String {
        if let existing = defaults.string(forKey: Keys.installId), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: Keys.installId)
        if defaults.double(forKey: Keys.installTimestampEpoch) == 0 {
            defaults.set(Date().timeIntervalSince1970, forKey: Keys.installTimestampEpoch)
        }
        return fresh
    }

    var installTimestampEpoch: TimeInterval {
        let v = defaults.double(forKey: Keys.installTimestampEpoch)
        if v > 0 { return v }
        let now = Date().timeIntervalSince1970
        defaults.set(now, forKey: Keys.installTimestampEpoch)
        return now
    }

    var weeklyGoalDays: Int {
        get {
            let v = defaults.integer(forKey: Keys.weeklyGoalDays)
            return v > 0 ? min(7, v) : ZeroWillpowerEngine.defaultWeeklyGoalDays
        }
        set { defaults.set(max(1, min(7, newValue)), forKey: Keys.weeklyGoalDays) }
    }

    var routineAnchor: RoutineAnchor {
        get { RoutineAnchor(rawValue: defaults.string(forKey: Keys.routineAnchor) ?? "") ?? .evening }
        set { defaults.set(newValue.rawValue, forKey: Keys.routineAnchor) }
    }

    var notificationsEnabled: Bool {
        get { defaults.bool(forKey: Keys.notificationsEnabled) }
        set { defaults.set(newValue, forKey: Keys.notificationsEnabled) }
    }

    var notificationCadence: NotificationCadence {
        get { NotificationCadence(rawValue: defaults.string(forKey: Keys.notificationCadence) ?? "") ?? .daily }
        set { defaults.set(newValue.rawValue, forKey: Keys.notificationCadence) }
    }

    var ignoredNotificationCount: Int {
        get { defaults.integer(forKey: Keys.ignoredNotifCount) }
        set { defaults.set(max(0, newValue), forKey: Keys.ignoredNotifCount) }
    }

    var lockScreenPrivate: Bool {
        get { defaults.object(forKey: Keys.lockScreenPrivate) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.lockScreenPrivate) }
    }

    var autoLearnAllLookups: Bool {
        get { defaults.bool(forKey: Keys.autoLearnAllLookups) }
        set { defaults.set(newValue, forKey: Keys.autoLearnAllLookups) }
    }

    /// Active Sprinter exam deadline plan: `ielts`, `toefl`, `torfl_patent` (empty when none).
    var sprinterExamTag: String {
        get { defaults.string(forKey: Keys.sprinterExamTag) ?? "" }
        set { defaults.set(newValue, forKey: Keys.sprinterExamTag) }
    }

    /// Exam date as days since 1970-01-01 (0 when no plan is active).
    var sprinterTargetEpochDay: Int {
        get { defaults.integer(forKey: Keys.sprinterTargetEpochDay) }
        set { defaults.set(max(0, newValue), forKey: Keys.sprinterTargetEpochDay) }
    }

    /// Opt-in, anonymous aggregate funnel metrics (no PII). Off by default.
    var analyticsOptIn: Bool {
        get { defaults.bool(forKey: Keys.analyticsOptIn) }
        set { defaults.set(newValue, forKey: Keys.analyticsOptIn) }
    }

    /// Local-calendar days since 1970-01-01 (matches the Android `LocalDate.toEpochDay()` contract).
    static func todayEpochDay(now: Date = .now) -> Int {
        let local = now.timeIntervalSince1970 + TimeInterval(TimeZone.current.secondsFromGMT(for: now))
        return Int(floor(local / 86_400))
    }

    /// Manual goals are explicit selections; keep an existing custom or legacy goal visible
    /// until the learner chooses a supported target. Do not rewrite stored settings.
    static func dailyGoalOptions(current: Int) -> [Int] {
        let ladder = [5, 10, 15, 25, 35, 50]
        guard current > 0, !ladder.contains(current) else { return ladder }
        return (ladder + [current]).sorted()
    }

    /// Cards per day needed to cover a ~120-card exam deck before the exam date.
    static func sprinterDailyPace(daysLeft: Int) -> Int {
        let d = max(1, daysLeft)
        let roundedUp = 120 / d + (120 % d == 0 ? 0 : 1)
        return min(50, max(5, roundedUp))
    }

    nonisolated static func buddyCode(for installId: String) -> String {
        let clean = installId.replacingOccurrences(of: "-", with: "")
        return "BD-" + String(clean.prefix(6)).uppercased()
    }

    func setSprinterPlan(examTag: String, targetEpochDay: Int) {
        sprinterExamTag = examTag
        sprinterTargetEpochDay = targetEpochDay
    }

    func clearSprinterPlan() {
        defaults.removeObject(forKey: Keys.sprinterExamTag)
        defaults.removeObject(forKey: Keys.sprinterTargetEpochDay)
    }

    /// Epoch seconds when the free trial started (0 when none).
    var trialStartEpoch: TimeInterval {
        get { defaults.double(forKey: Keys.trialStartEpoch) }
        set { defaults.set(newValue, forKey: Keys.trialStartEpoch) }
    }

    var ifThenPlan: String {
        get { defaults.string(forKey: Keys.ifThenPlan) ?? "" }
        set {
            let clean = String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            if clean.isEmpty {
                defaults.removeObject(forKey: Keys.ifThenPlan)
            } else {
                defaults.set(clean, forKey: Keys.ifThenPlan)
            }
        }
    }

    var recurringMistakes: [String: Int] {
        get {
            guard let data = defaults.data(forKey: Keys.recurringMistakes),
                  let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
                return [:]
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.recurringMistakes)
            }
        }
    }

    func recordMistakeWord(_ headword: String) {
        let word = String(headword.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !word.isEmpty else { return }
        var map = recurringMistakes
        map[word, default: 0] += 1
        let trimmed = map
            .sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .prefix(40)
        recurringMistakes = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
    }

    nonisolated static func recurringFocusWords(from counts: [String: Int], minCount: Int = 2, limit: Int = 8) -> [String] {
        counts
            .filter { $0.value >= minCount && !$0.key.isEmpty }
            .sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            .prefix(limit)
            .map(\.key)
    }

    var recurringFocusWords: [String] {
        Self.recurringFocusWords(from: recurringMistakes)
    }

    func clearRecurringMistakes() {
        defaults.removeObject(forKey: Keys.recurringMistakes)
    }

    func deletedFavoriteIds(for profileId: String) -> Set<Int64> {
        let arr = (defaults.array(forKey: Keys.deletedFavoriteIds(for: profileId)) as? [NSNumber]) ?? []
        return Set(arr.map(\.int64Value))
    }

    func recordDeletedFavoriteId(_ entryId: Int64, profileId: String? = nil) {
        let pid = profileId ?? activeProfile.id
        var list = ((defaults.array(forKey: Keys.deletedFavoriteIds(for: pid)) as? [NSNumber]) ?? []).map(\.int64Value)
        list.removeAll { $0 == entryId }
        list.append(entryId)
        if list.count > 500 {
            list = Array(list.suffix(500))
        }
        defaults.set(list.map { NSNumber(value: $0) }, forKey: Keys.deletedFavoriteIds(for: pid))
    }

    func clearDeletedFavoriteId(_ entryId: Int64, profileId: String? = nil) {
        let pid = profileId ?? activeProfile.id
        let list = ((defaults.array(forKey: Keys.deletedFavoriteIds(for: pid)) as? [NSNumber]) ?? [])
            .map(\.int64Value)
            .filter { $0 != entryId }
        defaults.set(list.map { NSNumber(value: $0) }, forKey: Keys.deletedFavoriteIds(for: pid))
    }

    enum ProfileImportError: Error { case needsPro }

    @discardableResult
    func mergeDeletedFavoriteIds(_ ids: [Int64], profileId: String) -> Set<Int64> {
        let existing = ((defaults.array(forKey: Keys.deletedFavoriteIds(for: profileId)) as? [NSNumber]) ?? []).map(\.int64Value)
        var combined: [Int64] = []
        var seen = Set<Int64>()
        for id in existing + ids {
            if seen.insert(id).inserted {
                combined.append(id)
            }
        }
        if combined.count > 500 {
            combined = Array(combined.suffix(500))
        }
        defaults.set(combined.map { NSNumber(value: $0) }, forKey: Keys.deletedFavoriteIds(for: profileId))
        return Set(combined)
    }

    var aiMemoryEnabled: Bool {
        get { defaults.object(forKey: Keys.aiMemoryEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.aiMemoryEnabled) }
    }

    var learnerGoalTag: String {
        get { defaults.string(forKey: Keys.learnerGoalTag) ?? "" }
        set { defaults.set(newValue, forKey: Keys.learnerGoalTag) }
    }

    // Access comes from verified StoreKit entitlements, never from a profile backup.
    var studyPlan: StudyPlan = .free
    var plusActive: Bool { studyPlan >= .plus }
    var adsRemoved = false
    private var dailyUsage: [String: Int] = [:] {
        didSet { defaults.set(dailyUsage, forKey: "study_daily_usage_v1") }
    }

    // One allowance per installation, shared across profiles and entry points.
    func remaining(_ feature: StudyAllowance, now: Date = .now) -> Int? {
        guard let limit = feature.limit(for: studyPlan) else { return nil }
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let used = dailyUsage["day"] == day ? dailyUsage[feature.rawValue, default: 0] : 0
        return max(0, limit - used)
    }

    func consume(_ feature: StudyAllowance, count: Int = 1, now: Date = .now) -> Bool {
        guard count > 0 else { return false }
        guard let available = remaining(feature, now: now) else { return true }
        guard count <= available else { return false }
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        if dailyUsage["day"] != day { dailyUsage = ["day": day] }
        dailyUsage[feature.rawValue, default: 0] += count
        return true
    }

    var adFreeUntilEpoch: TimeInterval {
        get { defaults.double(forKey: Keys.adFreeUntilEpoch) }
        set { defaults.set(newValue, forKey: Keys.adFreeUntilEpoch) }
    }

    private var milestoneRevision = UUID()

    private var milestoneKey: String? {
        let matches = profiles.filter { $0.id.utf8.elementsEqual(activeProfileId.utf8) }
        guard matches.count == 1, let profile = matches.first, profile.kind == .adult else { return nil }
        return "practice_milestones_v1_\(profile.createdAtMs)_\(Data(profile.id.utf8).base64EncodedString())"
    }

    var practiceMilestones: PracticeMilestones? {
        _ = milestoneRevision
        guard let key = milestoneKey, let data = defaults.data(forKey: key), data.count <= 16_384,
              let state = try? JSONDecoder().decode(PracticeMilestones.self, from: data), state.valid
        else { return nil }
        return state
    }

    // One owner-specific value contains the grant receipt, expiry, and pending replay journal.
    // Never recover an unknown grant by inspecting imported or legacy totals.
    func recordCompletedItem(id: Int64, unaided: Bool, at now: Date, current: () -> Bool) {
        guard current(), let key = milestoneKey else { return }
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded(.down))
        let dayKey = PracticeMilestones.localDayKey(now)
        let weekKey = PracticeMilestones.isoWeekKey(now)
        let receipt = QualifiedPracticeReceipt(
            receiptID: "wg_\(dayKey)_\(id)_\(unaided ? 1 : 0)",
            activityKind: .wordGame,
            ownerID: activeProfileId,
            itemID: id,
            unaided: unaided,
            completedAtEpochMs: nowMs,
            localDayKey: dayKey,
            isoWeekKey: weekKey,
            verifiedDurable: true
        )
        recordQualifiedPracticeReceipt(receipt, at: now, current: current)
        _ = key
    }

    private var pendingMilestoneKey: String? {
        milestoneKey.map { "pending_\($0)" }
    }

    /// Two-phase crash-safe persistence: persist pending receipt BEFORE projecting onto milestones.
    func recordQualifiedPracticeReceipt(_ receipt: QualifiedPracticeReceipt, at now: Date = Date(), current: () -> Bool) {
        guard current(), let key = milestoneKey, let pendingKey = pendingMilestoneKey,
              receipt.isValid(for: activeProfileId) else { return }
        var pendingQueue = loadPendingReceipts(forKey: pendingKey)
        if !pendingQueue.contains(where: { $0.receiptID == receipt.receiptID }),
           practiceMilestones?.appliedReceiptIDs.contains(receipt.receiptID) != true {
            pendingQueue.append(receipt)
            if pendingQueue.count > PracticeMilestones.maxPendingReceipts {
                pendingQueue.removeFirst(pendingQueue.count - PracticeMilestones.maxPendingReceipts)
            }
            guard let pendingData = try? JSONEncoder().encode(pendingQueue),
                  current(), pendingKey == pendingMilestoneKey else { return }
            defaults.set(pendingData, forKey: pendingKey)
        }
        replayPendingPracticeReceipts(at: now, current: current)
        _ = key
    }

    private func loadPendingReceipts(forKey pendingKey: String) -> [QualifiedPracticeReceipt] {
        guard let data = defaults.data(forKey: pendingKey), data.count <= 32_768,
              let list = try? JSONDecoder().decode([QualifiedPracticeReceipt].self, from: data)
        else { return [] }
        return list
    }

    /// Replays any persisted pending receipts on launch/resume without double-counting.
    func replayPendingPracticeReceipts(at now: Date = Date(), current: () -> Bool) {
        guard current(), let key = milestoneKey, let pendingKey = pendingMilestoneKey else { return }
        var pendingQueue = loadPendingReceipts(forKey: pendingKey)
        let legacyPending = practiceMilestones?.pendingReceipts ?? []
        if pendingQueue.isEmpty && legacyPending.isEmpty { return }
        for item in legacyPending where !pendingQueue.contains(where: { $0.receiptID == item.receiptID }) {
            pendingQueue.append(item)
        }
        var record: PracticeMilestones
        if defaults.object(forKey: key) == nil {
            let seedDay = pendingQueue.first.map {
                PracticeMilestones.localDay(Date(timeIntervalSince1970: Double($0.completedAtEpochMs) / 1000.0))
            } ?? PracticeMilestones.localDay(now)
            record = PracticeMilestones(day: seedDay, goal: dailyGoal)
        } else {
            guard let stored = practiceMilestones else { return }
            record = stored
        }
        record.pendingReceipts = pendingQueue
        record.replayPendingReceipts(expectedOwnerID: activeProfileId, target: dailyGoal)
        guard record.valid, let data = try? JSONEncoder().encode(record),
              current(), key == milestoneKey else { return }
        defaults.set(data, forKey: key)
        if defaults.data(forKey: key) == data {
            defaults.removeObject(forKey: pendingKey)
            milestoneRevision = UUID()
        }
    }

    var adsRemovedEffective: Bool {
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000.0).rounded(.down))
        return activeProfile.isChild || studyPlan >= .adFree || adsRemoved ||
            Date().timeIntervalSince1970 < adFreeUntilEpoch ||
            (practiceMilestones?.isGrantActive(nowEpochMs: nowMs) == true)
    }

    private func fluencyCheckpointKey(for ownerID: String) -> String {
        "fluency_checkpoint_v1_\(Data(ownerID.utf8).base64EncodedString())"
    }

    private func fluencyIncarnationKey(for ownerID: String) -> String {
        "fluency_incarnation_v1_\(Data(ownerID.utf8).base64EncodedString())"
    }

    /// Persistent per-profile store incarnation surviving process restarts (reset on profile deletion).
    func fluencyStoreIncarnation(for ownerID: String) -> String {
        guard !ownerID.isEmpty else { return "" }
        let key = fluencyIncarnationKey(for: ownerID)
        if let existing = defaults.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        defaults.set(created, forKey: key)
        return created
    }

    /// Owner-scoped durable Fluency Sprint checkpoint storage (never shared across profiles).
    func fluencyCheckpointData(for ownerID: String) -> Data? {
        guard !ownerID.isEmpty else { return nil }
        return defaults.data(forKey: fluencyCheckpointKey(for: ownerID))
    }

    func saveFluencyCheckpointData(_ data: Data?, for ownerID: String) {
        guard !ownerID.isEmpty else { return }
        let key = fluencyCheckpointKey(for: ownerID)
        if let data, data.count <= 16_384 {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    func syncWidgetWeeklyProgress(completedDays: Int, goalDays: Int) {
        let shared = UserDefaults(suiteName: "group.com.shohlabs.langlearn") ?? defaults
        shared.set(max(0, completedDays), forKey: "widget_weekly_completed")
        shared.set(max(1, goalDays), forKey: "widget_weekly_goal")
    }

    var referralCode: String {
        get { defaults.string(forKey: Keys.referralCode) ?? "" }
        set { defaults.set(newValue, forKey: Keys.referralCode) }
    }

    var referredByCode: String {
        get { defaults.string(forKey: Keys.referredByCode) ?? "" }
        set { defaults.set(newValue, forKey: Keys.referredByCode) }
    }

    var referralPromptCount: Int {
        get { defaults.integer(forKey: Keys.referralPromptCount) }
        set { defaults.set(max(0, newValue), forKey: Keys.referralPromptCount) }
    }

    var syncCode: String {
        get { defaults.string(forKey: Keys.syncCode) ?? "" }
        set { defaults.set(newValue, forKey: Keys.syncCode) }
    }

    var duelSessionSecret: String {
        if let existing = defaults.string(forKey: Keys.duelSessionSecret), !existing.isEmpty {
            return existing
        }
        let fresh = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(fresh, forKey: Keys.duelSessionSecret)
        return fresh
    }

    var remoteConfigCacheJson: String {
        get { defaults.string(forKey: Keys.remoteConfigCacheJson) ?? "" }
        set { defaults.set(newValue, forKey: Keys.remoteConfigCacheJson) }
    }

    var remoteConfigFetchedAtEpoch: TimeInterval {
        get { defaults.double(forKey: Keys.remoteConfigFetchedAtEpoch) }
        set { defaults.set(newValue, forKey: Keys.remoteConfigFetchedAtEpoch) }
    }

    var lastSyncedBuddySignature: String {
        get { defaults.string(forKey: Keys.lastSyncedBuddySig) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastSyncedBuddySig) }
    }

    var duelLeagueOptOut: Bool {
        get { defaults.bool(forKey: Keys.duelLeagueOptOut) }
        set { defaults.set(newValue, forKey: Keys.duelLeagueOptOut) }
    }

    @discardableResult
    func grantLearningCoins(
        amount: Int,
        kind: String,
        reason: String,
        idempotencyKey: String,
        context: ModelContext
    ) -> Bool {
        guard amount > 0 else { return false }
        let existing = (try? context.fetch(FetchDescriptor<CoinTransactionRecord>(predicate: #Predicate { $0.id == idempotencyKey })))?.first
        if existing != nil { return false }
        context.insert(CoinTransactionRecord(id: idempotencyKey, amount: amount, kind: kind, reason: reason, status: "pending", synced: false))
        try? context.save()
        return true
    }

    @MainActor
    @discardableResult
    func syncPendingCoinTransactions(context: ModelContext) async -> Int {
        let descriptor = FetchDescriptor<CoinTransactionRecord>(
            predicate: #Predicate { $0.synced == false },
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let pending = (try? context.fetch(descriptor)) ?? []
        guard !pending.isEmpty else { return 0 }
        let inst = installId
        let batch = pending.map {
            SupabaseSyncClient.BatchCoinItem(idempotencyKey: $0.id, amount: $0.amount, kind: $0.kind, reason: $0.reason)
        }
        if let batchMap = await SupabaseSyncClient.shared.recordCoinTransactionsBatch(installId: inst, items: batch) {
            var settled = 0
            for tx in pending {
                guard let ok = batchMap[tx.id] else { continue }
                tx.status = ok ? "credited" : "rejected"
                tx.synced = true
                settled += 1
            }
            try? context.save()
            return settled
        }
        var settled = 0
        for tx in pending {
            let res = await SupabaseSyncClient.shared.recordCoinTransactionDetailed(
                installId: inst,
                amount: tx.amount,
                kind: tx.kind,
                reason: tx.reason,
                idempotencyKey: tx.id
            )
            if !res.reachable { break }
            tx.status = res.ok ? "credited" : "rejected"
            tx.synced = true
            settled += 1
        }
        try? context.save()
        return settled
    }

    @discardableResult
    func spendCoins(amount: Int, kind: String, reason: String, context: ModelContext) -> Bool {
        guard amount > 0 else { return false }
        let all = (try? context.fetch(FetchDescriptor<CoinTransactionRecord>())) ?? []
        let balance = all.filter { $0.status != "reversed" && $0.status != "rejected" }.reduce(0) { $0 + $1.amount }
        guard balance >= amount else { return false }
        let id = "spend_\(Int(Date().timeIntervalSince1970 * 1000))_\(kind)"
        context.insert(CoinTransactionRecord(id: id, amount: -amount, kind: kind, reason: reason, status: "pending", synced: false))
        try? context.save()
        return true
    }

    func recordAmbientReview(
        entryId: Int64,
        lang: String,
        headword: String,
        preview: String,
        knewIt: Bool,
        skill: LearningSkill = .recognition,
        context: ModelContext
    ) {
        let now = Date()
        let existing = (try? context.fetch(FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == entryId })))?.first
        let currentFsrs = existing.map {
            FsrsState(
                stabilityDays: $0.stabilityDays,
                difficulty: $0.difficulty,
                reps: $0.repetitions,
                lapses: $0.lapses,
                vocabState: VocabState(rawValue: $0.vocabState) ?? .learning,
                recognitionReps: $0.recognitionReps,
                productionReps: $0.productionReps,
                contextReps: $0.contextReps,
                listeningReps: $0.listeningReps,
                formReps: $0.formReps,
                collocationReps: $0.collocationReps,
                calibratedGuesses: $0.calibratedGuesses,
                overconfidentErrors: $0.overconfidentErrors
            )
        } ?? FsrsState()
        let elapsedDays = existing?.lastReviewedAt.map { max(0.0, now.timeIntervalSince($0) / FsrsScheduler.daySeconds) } ?? 0.0
        let res = FsrsScheduler.review(
            current: currentFsrs,
            rating: knewIt ? .good : .again,
            elapsedDays: elapsedDays,
            now: now,
            context: ReviewContext(skill: skill)
        )
        if let existing {
            existing.masteryStage = min(4, max(0, existing.masteryStage + (knewIt ? 1 : -1)))
            existing.repetitions = res.state.reps
            existing.intervalDays = res.intervalDays
            existing.nextReviewAt = res.nextReviewAt
            existing.stabilityDays = res.state.stabilityDays
            existing.lapses = res.state.lapses
            existing.lastReviewedAt = now
            existing.difficulty = res.state.difficulty
            existing.vocabState = res.state.vocabState.rawValue
            existing.recognitionReps = res.state.recognitionReps
            existing.productionReps = res.state.productionReps
            existing.contextReps = res.state.contextReps
            existing.listeningReps = res.state.listeningReps
            existing.formReps = res.state.formReps
            existing.collocationReps = res.state.collocationReps
            existing.calibratedGuesses = res.state.calibratedGuesses
            existing.overconfidentErrors = res.state.overconfidentErrors
        } else {
            context.insert(FlashcardProgress(
                entryId: entryId,
                lang: lang,
                headword: headword,
                preview: preview,
                repetitions: res.state.reps,
                intervalDays: res.intervalDays,
                nextReviewAt: res.nextReviewAt,
                masteryStage: knewIt ? 1 : 0,
                stabilityDays: res.state.stabilityDays,
                lapses: res.state.lapses,
                lastReviewedAt: now,
                difficulty: res.state.difficulty,
                vocabState: res.state.vocabState.rawValue,
                recognitionReps: res.state.recognitionReps,
                productionReps: res.state.productionReps,
                contextReps: res.state.contextReps,
                listeningReps: res.state.listeningReps,
                formReps: res.state.formReps,
                collocationReps: res.state.collocationReps,
                calibratedGuesses: res.state.calibratedGuesses,
                overconfidentErrors: res.state.overconfidentErrors
            ))
        }
        let dk = WordGameEngine.dateKey(for: now)
        if let log = (try? context.fetch(FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == dk })))?.first {
            log.wordsReviewed += 1
            log.xpEarned += knewIt ? 8 : 3
            log.studySeconds += 3
            if knewIt { log.correctReviews += 1 }
        } else {
            context.insert(DailyStudyLog(dateKey: dk, wordsReviewed: 1, wordsLearned: 0, xpEarned: knewIt ? 8 : 3, roundsCompleted: 0, studySeconds: 3, correctReviews: knewIt ? 1 : 0))
        }
        try? context.save()
    }

    func logGrammarDailyActivity(xpDelta: Int, roundsDelta: Int = 1, context: ModelContext, now: Date = .now) {
        let dk = WordGameEngine.dateKey(for: now)
        if let log = (try? context.fetch(FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == dk })))?.first {
            log.xpEarned += xpDelta
            log.roundsCompleted += roundsDelta
        } else {
            context.insert(DailyStudyLog(
                dateKey: dk,
                wordsReviewed: 0,
                wordsLearned: 0,
                xpEarned: xpDelta,
                roundsCompleted: roundsDelta,
                studySeconds: 0,
                correctReviews: 0
            ))
        }
        try? context.save()
    }

    // MARK: - Multi-user profiles

    var profiles: [LearnerProfile] {
        didSet {
            // A role edit may preserve the active ID. Revoke captures made under the old
            // role synchronously, including an adult → child → adult transition.
            let previousMatches = oldValue.filter { $0.id == activeProfileId }
            let currentMatches = profiles.filter { $0.id == activeProfileId }
            if previousMatches.count != 1 || currentMatches.count != 1
                || previousMatches.first?.id.utf8.elementsEqual(activeProfileId.utf8) != true
                || currentMatches.first?.id.utf8.elementsEqual(activeProfileId.utf8) != true
                || previousMatches.first?.kind != currentMatches.first?.kind
                || previousMatches.first?.createdAtMs != currentMatches.first?.createdAtMs {
                invalidateSavedWordRoutes()
            }
            if let data = try? JSONEncoder().encode(profiles) {
                defaults.set(data, forKey: Keys.profilesData)
            }
        }
    }

    private(set) var savedWordActivation = UUID()

    var activeProfileId: String {
        didSet {
            if !activeProfileId.utf8.elementsEqual(oldValue.utf8) { invalidateSavedWordRoutes() }
            defaults.set(activeProfileId, forKey: Keys.activeProfileId)
        }
    }

    /// Invalidate old row callbacks and open saved snapshots, including when restore keeps the same profile.
    func invalidateSavedWordRoutes() {
        savedWordActivation = UUID()
    }

    var activeProfile: LearnerProfile {
        profiles.first(where: { $0.id == activeProfileId })
            ?? profiles.first
            ?? LearnerProfile.defaultProfile()
    }

    var profileStats: [String: ProfileStatsSnapshot] {
        didSet {
            if let data = try? JSONEncoder().encode(Array(profileStats.values)) {
                defaults.set(data, forKey: Keys.profileStatsData)
            }
        }
    }

    var askWhoIsLearning: Bool {
        didSet { defaults.set(askWhoIsLearning, forKey: Keys.askWhoIsLearning) }
    }

    var lastProfileSwitchEpoch: TimeInterval {
        didSet { defaults.set(lastProfileSwitchEpoch, forKey: Keys.lastProfileSwitchEpoch) }
    }

    // MARK: - Device-wide & per-profile settings

    /// First-launch welcome flow (language, daily goal, level) has been finished or skipped.
    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    /// Process-local receipt fence for explicit dictionary-mode actions, including ABA.
    private(set) var dictionaryModeActivation = UUID()

    var mode: DictionaryMode {
        didSet {
            if mode != oldValue { dictionaryModeActivation = UUID() }
            defaults.set(mode.rawValue, forKey: Keys.mode)
        }
    }

    var appLanguage: AppLanguage {
        didSet {
            defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage)
            AppLanguage.current = appLanguage
        }
    }

    /// Per-profile language the learning game pairs with Tajik (Russian or English). Independent of the dictionary mode.
    var studyMode: DictionaryMode {
        didSet {
            guard !isReloadingProfileSettings else { return }
            defaults.set(studyMode.rawValue, forKey: Keys.studyMode(for: activeProfile.id))
            if activeProfile.id == LearnerProfile.defaultProfileId {
                defaults.set(studyMode.rawValue, forKey: Keys.studyMode)
            }
            if oldValue != studyMode {
                reloadPlacementForActiveProfileAndMode()
            }
        }
    }

    var theme: ThemeSetting {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }

    /// 0.42 (slow ~0.75x) or 0.5 (Apple's default normal rate).
    var slowSpeech: Bool {
        didSet { defaults.set(slowSpeech, forKey: Keys.speechRate) }
    }

    var fontScale: FontScaleSetting {
        didSet { defaults.set(fontScale.rawValue, forKey: Keys.fontScale) }
    }

    var dailyGoal: Int {
        didSet {
            guard !isReloadingProfileSettings else { return }
            defaults.set(dailyGoal, forKey: Keys.dailyGoal(for: activeProfile.id))
            if activeProfile.id == LearnerProfile.defaultProfileId {
                defaults.set(dailyGoal, forKey: Keys.dailyGoal)
            }
        }
    }

    // Legacy placement values lack evidence and must never seed a curriculum.
    var placementBaselineWords: Int { 0 }
    var hasCompletedPlacement: Bool { practiceState.report != nil }
    private(set) var practiceState = PracticeState()
    private(set) var practiceSessionID = UUID()

    private func practiceKey(_ profile: String, _ mode: DictionaryMode) -> String {
        "english_practice_v1_\(profile)_\(mode.rawValue)"
    }

    struct PracticeCheckOrigin: Equatable, Sendable {
        fileprivate let settingsID: ObjectIdentifier
        fileprivate let profileID: [UInt8]
        fileprivate let profileCreatedAtMs: Int64
        fileprivate let profileRole: String
        fileprivate let activation: UUID
        fileprivate let studyMode: DictionaryMode
        fileprivate let studySession: UUID
        fileprivate let mountGeneration: UUID
        fileprivate let contextID: ObjectIdentifier
        fileprivate let containerID: ObjectIdentifier

        fileprivate func sameRegisteredOwner(as other: Self) -> Bool {
            settingsID == other.settingsID && profileID == other.profileID
                && profileCreatedAtMs == other.profileCreatedAtMs && profileRole == other.profileRole
                && activation == other.activation && studyMode == other.studyMode
                && contextID == other.contextID && containerID == other.containerID
        }
    }

    struct PracticeCheckLaunchReceipt: Identifiable, Equatable, Sendable {
        let id: UUID
        fileprivate let owner: PracticeCheckOrigin
        fileprivate let previousAttempt: UUID?
        fileprivate let generation: UUID
    }

    @MainActor
    func capturePracticeCheckLaunchReceipt(owningContext: ModelContext,
                                          mountedOrigin: SavedWordProfileOrigin?) -> PracticeCheckLaunchReceipt? {
        guard let owner = capturePracticeCheckOrigin(owningContext: owningContext,
                                                      mountedOrigin: mountedOrigin) else { return nil }
        return .init(id: UUID(), owner: owner, previousAttempt: practiceCheckAttempt, generation: practiceCheckLaunchGeneration)
    }

    @MainActor
    func isCurrentPracticeCheckLaunch(_ receipt: PracticeCheckLaunchReceipt, owningContext: ModelContext,
                                      mountedOrigin: SavedWordProfileOrigin?) -> Bool {
        practiceCheckLaunchGeneration == receipt.generation && practiceCheckAttempt == receipt.previousAttempt
            && capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == receipt.owner
    }

    private enum PracticeCheckPreferenceValue: Equatable {
        case missing
        case bytes(Data)
        case unsupported
    }

    private struct PracticeCheckPreferenceSnapshot {
        let key: String
        let value: PracticeCheckPreferenceValue
    }

    @ObservationIgnored private var practiceCheckPreference: PracticeCheckPreferenceSnapshot?
    private var practiceCheckLaunchGeneration = UUID()
    private var practiceCheckMountGeneration = UUID()
    private(set) var practiceCheckAttempt: UUID?

    private func readPracticeCheckPreference(_ key: String) -> PracticeCheckPreferenceValue {
        guard let value = defaults.object(forKey: key) else { return .missing }
        guard let bytes = value as? Data else { return .unsupported }
        return .bytes(bytes)
    }

    private func practiceCheckKey(_ origin: PracticeCheckOrigin) -> String {
        practiceKey(String(decoding: origin.profileID, as: UTF8.self), origin.studyMode)
    }

    @MainActor
    private func verifyPracticeCheckPreimage(_ origin: PracticeCheckOrigin) -> PracticeCheckPreferenceSnapshot? {
        let key = practiceCheckKey(origin)
        guard let preimage = practiceCheckPreference, preimage.key == key,
              readPracticeCheckPreference(key) == preimage.value else {
            // Retire the attempt and open the newly observed local value, never overwrite it from a stale draft.
            reloadPlacementValues(for: String(decoding: origin.profileID, as: UTF8.self), mode: origin.studyMode)
            return nil
        }
        return preimage
    }

    @MainActor
    func currentPracticeCheckState(owningContext: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                                   origin: PracticeCheckOrigin) -> PracticeState? {
        guard capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == origin,
              let preimage = practiceCheckPreference, preimage.key == practiceCheckKey(origin),
              readPracticeCheckPreference(preimage.key) == preimage.value else { return nil }
        return practiceState
    }

    @MainActor
    func capturePracticeCheckOrigin(owningContext: ModelContext,
                                    mountedOrigin: SavedWordProfileOrigin?) -> PracticeCheckOrigin? {
        let id = activeProfileId
        let registered = profiles.filter { $0.id == id }
        guard studyMode.supportsEnglishPractice, let mountedOrigin,
              registered.count == 1, let profile = registered.first,
              profile.id.utf8.elementsEqual(id.utf8),
              mountedOrigin.profileID.utf8.elementsEqual(id.utf8),
              mountedOrigin.activation == savedWordActivation,
              let container = containersByProfile[id], owningContext.container === container,
              mountedOrigin.containerID == ObjectIdentifier(container) else { return nil }
        return PracticeCheckOrigin(settingsID: ObjectIdentifier(self), profileID: Array(id.utf8),
                                   profileCreatedAtMs: profile.createdAtMs, profileRole: profile.kind.rawValue,
                                   activation: savedWordActivation, studyMode: studyMode,
                                   studySession: practiceSessionID, mountGeneration: practiceCheckMountGeneration,
                                   contextID: ObjectIdentifier(owningContext),
                                   containerID: ObjectIdentifier(container))
    }

    /// Only a fresh screen may recover an externally replaced preference.
    /// Re-read the exact current registered owner's value without writing it.
    /// Existing invalidated mounts must not call this to acquire a new session.
    @MainActor
    func prepareFreshPracticeCheckMount(owningContext: ModelContext,
                                       mountedOrigin: SavedWordProfileOrigin?,
                                       launch: PracticeCheckLaunchReceipt) -> PracticeCheckOrigin? {
        guard isCurrentPracticeCheckLaunch(launch, owningContext: owningContext, mountedOrigin: mountedOrigin) else { return nil }
        let captured = launch.owner
        if currentPracticeCheckState(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: captured) != nil {
            guard isCurrentPracticeCheckLaunch(launch, owningContext: owningContext, mountedOrigin: mountedOrigin) else { return nil }
            // Supersede the old mounted screen even when the stored bytes
            // are unchanged and neither screen has started an attempt.
            // Do not invalidate other learning routes' practiceSessionID.
            practiceCheckAttempt = nil
            practiceCheckMountGeneration = UUID()
            practiceCheckLaunchGeneration = UUID()
            guard let admitted = capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin),
                  admitted.sameRegisteredOwner(as: captured), admitted.studySession == captured.studySession,
                  admitted.mountGeneration != captured.mountGeneration,
                  currentPracticeCheckState(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: admitted) != nil,
                  capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == admitted,
                  practiceCheckAttempt == nil else { return nil }
            return admitted
        }
        // The cached read is stale or unusable. Retire the old attempt/session
        // before exposing any replacement, and keep malformed data untouched.
        guard isCurrentPracticeCheckLaunch(launch, owningContext: owningContext, mountedOrigin: mountedOrigin) else { return nil }
        reloadPlacementValues(for: String(decoding: captured.profileID, as: UTF8.self), mode: captured.studyMode)
        guard let recovered = capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin),
              recovered.sameRegisteredOwner(as: captured),
              recovered.mountGeneration != captured.mountGeneration, recovered.studySession != captured.studySession,
              currentPracticeCheckState(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: recovered) != nil,
              capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == recovered,
              practiceCheckAttempt == nil else { return nil }
        // The renewed session already invalidates the prior launch receipt.
        return recovered
    }

    @MainActor
    func beginPracticeCheck(owningContext: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                            origin: PracticeCheckOrigin) -> UUID? {
        guard capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == origin,
              verifyPracticeCheckPreimage(origin) != nil else { return nil }
        let attempt = UUID()
        practiceCheckAttempt = attempt
        practiceCheckLaunchGeneration = UUID()
        return attempt
    }

    @MainActor
    func endPracticeCheck(attempt: UUID) {
        if practiceCheckAttempt == attempt {
            practiceCheckAttempt = nil
            practiceCheckLaunchGeneration = UUID()
        }
    }

    @MainActor
    private func hasPracticeCheckAuthority(owningContext: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                                           origin: PracticeCheckOrigin, attempt: UUID) -> Bool {
        practiceCheckAttempt == attempt
            && capturePracticeCheckOrigin(owningContext: owningContext, mountedOrigin: mountedOrigin) == origin
    }

    @MainActor
    func ownsPracticeCheck(owningContext: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                           origin: PracticeCheckOrigin, attempt: UUID) -> Bool {
        hasPracticeCheckAuthority(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt)
            && currentPracticeCheckState(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin) != nil
    }

    @MainActor
    func savePractice(_ state: PracticeState, owningContext: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
                      origin: PracticeCheckOrigin, attempt: UUID) -> Bool {
        guard hasPracticeCheckAuthority(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt),
              let data = try? JSONEncoder().encode(state),
              let preimage = verifyPracticeCheckPreimage(origin) else { return false }
        defaults.set(data, forKey: preimage.key)
        let observed = readPracticeCheckPreference(preimage.key)
        guard hasPracticeCheckAuthority(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt) else { return false }
        // This compares process-local preference values; it is not a disk flush or cross-process CAS.
        if observed == .bytes(data) {
            practiceCheckPreference = PracticeCheckPreferenceSnapshot(key: preimage.key, value: observed)
            practiceState = state
            return true
        }
        if observed != preimage.value {
            // An unexpected changed value has unknown provenance. Its contents survive; old callbacks do not.
            reloadPlacementValues(for: String(decoding: origin.profileID, as: UTF8.self), mode: origin.studyMode)
        }
        return false
    }

    // MARK: - Weekly Challenges (per profile, WEEKLY_CHALLENGES.md §7)

    /// Stable 24-bit nonzero sender tag of the active profile, generated once and persisted.
    var senderTag: Int {
        didSet {
            guard !isReloadingProfileSettings else { return }
            defaults.set(senderTag, forKey: Keys.senderTag(for: activeProfile.id))
        }
    }

    /// Raw per-profile "show my name on share cards" preference. The public getter masks it to
    /// `false` for child profiles; persistence happens through the public setter.
    private var storedShowNameOnShareCards = true

    /// Whether the profile name may be embedded in Challenge Codes and share cards. Always `false`
    /// for child profiles (WEEKLY_CHALLENGES.md §6.1).
    var showNameOnShareCards: Bool {
        get { activeProfile.isChild ? false : storedShowNameOnShareCards }
        set {
            guard !isReloadingProfileSettings else { return }
            storedShowNameOnShareCards = newValue
            defaults.set(newValue, forKey: Keys.showNameOnShareCards(for: activeProfile.id))
        }
    }

    /// Streak Shields earned through the Steady Habit weekly quest (default 0 per profile).
    var streakShieldsAvailable: Int {
        didSet {
            guard !isReloadingProfileSettings else { return }
            defaults.set(streakShieldsAvailable, forKey: Keys.streakShieldsAvailable(for: activeProfile.id))
        }
    }

    /// Persisted sender tag for any profile, or `0` when none has been generated yet.
    func senderTag(for profileId: String) -> Int {
        let raw = defaults.integer(forKey: Keys.senderTag(for: profileId))
        return (1...0xFF_FFFF).contains(raw) ? raw : 0
    }

    /// Returns the profile's sender tag, generating and persisting a 24-bit nonzero one on first use.
    @discardableResult
    func ensureSenderTag(for profileId: String) -> Int {
        let existing = senderTag(for: profileId)
        if existing != 0 { return existing }
        let generated = Int.random(in: 1...0xFF_FFFF)
        defaults.set(generated, forKey: Keys.senderTag(for: profileId))
        if profileId == activeProfile.id, !isReloadingProfileSettings {
            senderTag = generated
        }
        return generated
    }

    /// Grants `count` Streak Shields to the active profile (Steady Habit weekly quest reward).
    func addStreakShield(_ count: Int = 1) {
        guard count != 0 else { return }
        streakShieldsAvailable = max(0, streakShieldsAvailable + count)
    }

    var placementLevel: CefrLevel? { nil }

    var avSpeechRate: Float {
        slowSpeech ? 0.38 : 0.5
    }

    init(defaults: UserDefaults = .standard, preOpenInventory: PreOpenStorageInventory? = nil) {
        self.defaults = defaults
        self.preOpenInventory = preOpenInventory ?? PreOpenLegacyInventory.scanDefault()
        self.dailyUsage = defaults.dictionary(forKey: "study_daily_usage_v1") as? [String: Int] ?? [:]
        let loadedProfiles: [LearnerProfile] = {
            if let data = defaults.data(forKey: Keys.profilesData),
               let list = try? JSONDecoder().decode([LearnerProfile].self, from: data),
               !list.isEmpty {
                return list
            }
            return [LearnerProfile.defaultProfile()]
        }()
        let savedActiveId = defaults.string(forKey: Keys.activeProfileId)
        let resolvedActive = loadedProfiles.first(where: { $0.id == savedActiveId }) ?? loadedProfiles[0]

        let loadedStats: [String: ProfileStatsSnapshot] = {
            if let data = defaults.data(forKey: Keys.profileStatsData),
               let list = try? JSONDecoder().decode([ProfileStatsSnapshot].self, from: data) {
                return Dictionary(uniqueKeysWithValues: list.map { ($0.profileId, $0) })
            }
            return [:]
        }()

        self.profiles = loadedProfiles
        self.activeProfileId = resolvedActive.id
        self.profileStats = loadedStats
        self.askWhoIsLearning = defaults.object(forKey: Keys.askWhoIsLearning) as? Bool ?? true
        self.lastProfileSwitchEpoch = defaults.double(forKey: Keys.lastProfileSwitchEpoch)

        let savedMode = defaults.string(forKey: Keys.mode).flatMap(DictionaryMode.init(rawValue:)) ?? .tjRu
        let savedAppLanguage = defaults.string(forKey: Keys.appLanguage).flatMap(AppLanguage.init(rawValue:))
            ?? AppLanguage.defaultLanguage()
        let savedTheme = defaults.string(forKey: Keys.theme).flatMap(ThemeSetting.init(rawValue:)) ?? .system
        let savedScale = defaults.string(forKey: Keys.fontScale).flatMap(FontScaleSetting.init(rawValue:)) ?? .medium
        self.mode = savedMode
        self.appLanguage = savedAppLanguage
        AppLanguage.current = savedAppLanguage
        self.theme = savedTheme
        self.slowSpeech = defaults.bool(forKey: Keys.speechRate)
        self.fontScale = savedScale

        // Placeholder initialization before loading active profile's scoped values
        self.studyMode = .tjEn
        self.dailyGoal = resolvedActive.kind.defaultDailyGoal
        self.senderTag = 0
        self.streakShieldsAvailable = 0

        // Existing users who already changed a setting never see onboarding; RootView also checks for saved data.
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool
            ?? Keys.legacyUsageMarkers.contains { defaults.object(forKey: $0) != nil }

        reloadActiveProfileSettings()
    }

    private func reloadActiveProfileSettings() {
        isReloadingProfileSettings = true
        defer { isReloadingProfileSettings = false }

        let profile = activeProfile
        let isDef = profile.id == LearnerProfile.defaultProfileId

        let studyRaw = defaults.string(forKey: Keys.studyMode(for: profile.id))
            ?? (isDef ? defaults.string(forKey: Keys.studyMode) : nil)
        self.studyMode = studyRaw.flatMap(DictionaryMode.init(rawValue:)) ?? .tjEn

        let scopedGoal = defaults.integer(forKey: Keys.dailyGoal(for: profile.id))
        let fallbackGoal = isDef ? defaults.integer(forKey: Keys.dailyGoal) : 0
        let resolvedGoal = scopedGoal > 0 ? scopedGoal : (fallbackGoal > 0 ? fallbackGoal : profile.kind.defaultDailyGoal)
        self.dailyGoal = resolvedGoal

        reloadPlacementValues(for: profile.id, mode: studyMode)

        // Weekly Challenges: lazily generate the sender tag once, then keep it stable per profile.
        self.senderTag = ensureSenderTag(for: profile.id)
        self.streakShieldsAvailable = max(0, defaults.integer(forKey: Keys.streakShieldsAvailable(for: profile.id)))
        self.storedShowNameOnShareCards =
            (defaults.object(forKey: Keys.showNameOnShareCards(for: profile.id)) as? Bool) ?? true
    }

    private func reloadPlacementForActiveProfileAndMode() {
        isReloadingProfileSettings = true
        defer { isReloadingProfileSettings = false }
        reloadPlacementValues(for: activeProfile.id, mode: studyMode)
    }

    private func reloadPlacementValues(for profileId: String, mode: DictionaryMode) {
        practiceSessionID = UUID()
        practiceCheckAttempt = nil
        practiceCheckPreference = nil
        practiceCheckLaunchGeneration = UUID()
        practiceCheckMountGeneration = UUID()
        practiceState = PracticeState()
        guard mode.supportsEnglishPractice else { return }
        let key = practiceKey(profileId, mode)
        let raw = readPracticeCheckPreference(key)
        switch raw {
        case .missing:
            practiceCheckPreference = PracticeCheckPreferenceSnapshot(key: key, value: raw)
        case .bytes(let data):
            guard let state = try? JSONDecoder().decode(PracticeState.self, from: data) else { return }
            practiceCheckPreference = PracticeCheckPreferenceSnapshot(key: key, value: raw)
            practiceState = state
        case .unsupported:
            break
        }
    }

    var diagnosticWeakGrammarUnitIds: [String] { [] }
    var diagnosticVocabFloorRank: Int { 0 }

    var recentGrammarFsrsItemIds: [String] {
        get { defaults.stringArray(forKey: Keys.recentGrammarFsrsItemIds(for: activeProfile.id)) ?? [] }
        set { defaults.set(newValue, forKey: Keys.recentGrammarFsrsItemIds(for: activeProfile.id)) }
    }

    func recordGrammarFsrsSeenItems(_ ids: [String]) {
        let cleaned = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }
        let existing = recentGrammarFsrsItemIds
        let merged = Array((existing.filter { !cleaned.contains($0) } + cleaned).suffix(60))
        recentGrammarFsrsItemIds = merged
    }


    func submitContentFeedback(itemId: String, userInput: String) {
        let inst = installId
        Task {
            _ = await SupabaseSyncClient.shared.submitContentFeedback(
                installId: inst,
                entryId: nil,
                headword: itemId,
                feedbackType: "appeal_i_was_right",
                payload: ["item_id": itemId, "user_input": userInput]
            )
        }
    }


    func recordErrorEvent(
        context: SwiftData.ModelContext,
        category: String,
        source: String,
        itemId: String,
        sessionId: String,
        expectedText: String = "",
        actualText: String = ""
    ) {
        let rec = ErrorEventRecord(
            category: category,
            source: source,
            itemId: itemId,
            sessionId: sessionId,
            expectedText: expectedText,
            actualText: actualText,
            createdAt: Date.now
        )
        context.insert(rec)

        let desc = FetchDescriptor<ErrorEventRecord>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        if let all = try? context.fetch(desc), all.count > 500 {
            for old in all.dropFirst(500) {
                context.delete(old)
            }
        }
        try? context.save()
    }

    @MainActor
    func saveChunkCard(
        context: ModelContext,
        phrase: String,
        baseEntryId: Int64? = nil,
        contextSentence: String = "",
        translationL1: String = "",
        sourceType: String = "graded_reader",
        sourceId: String = ""
    ) {
        let clean = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let key = TextNormalizer.searchKey(clean)
        let normKey = key.isEmpty ? clean.lowercased() : key
        let desc = FetchDescriptor<ChunkCardRecord>(predicate: #Predicate { $0.normalizedKey == normKey })
        if let existing = try? context.fetch(desc).first {
            if !contextSentence.isEmpty { existing.contextSentence = contextSentence }
            if !translationL1.isEmpty { existing.translationL1 = translationL1 }
            if let eid = baseEntryId { existing.baseEntryId = eid }
        } else {
            context.insert(ChunkCardRecord(
                phrase: clean,
                normalizedKey: normKey,
                baseEntryId: baseEntryId,
                contextSentence: contextSentence,
                translationL1: translationL1,
                sourceType: sourceType,
                sourceId: sourceId
            ))
        }
        try? context.save()
    }

    @MainActor
    func saveGradedStoryProgress(
        context: ModelContext,
        storyId: String,
        completed: Bool,
        comprehensionScore: Int
    ) {
        let desc = FetchDescriptor<GradedStoryProgressRecord>(predicate: #Predicate { $0.storyId == storyId })
        if let existing = try? context.fetch(desc).first {
            existing.completed = existing.completed || completed
            existing.comprehensionScore = max(existing.comprehensionScore, comprehensionScore)
            existing.lastReadAt = .now
        } else {
            context.insert(GradedStoryProgressRecord(
                storyId: storyId,
                completed: completed,
                comprehensionScore: comprehensionScore,
                lastReadAt: .now
            ))
        }
        try? context.save()
    }

    var immersionModeRaw: String {
        get { defaults.string(forKey: "immersion_mode_\(activeProfile.id)") ?? ImmersionMode.support.rawValue }
        set { defaults.set(newValue, forKey: "immersion_mode_\(activeProfile.id)") }
    }

    var immersionMode: ImmersionMode {
        get { ImmersionMode(rawValue: immersionModeRaw) ?? .support }
        set { immersionModeRaw = newValue.rawValue }
    }

    // MARK: - Profile CRUD (Max 3 profiles per phone)

    @discardableResult
    func addProfile(
        name: String,
        avatar: String,
        colorHex: String,
        kind: ProfileKind = .adult,
        switchToNew: Bool = true,
        now: Date = .now
    ) -> LearnerProfile? {
        guard profiles.count < studyPlan.profileLimit else { return nil }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        let cleanName = trimmed.isEmpty ? LearnerProfile.defaultName : trimmed
        let cleanAvatar = avatar.isEmpty ? LearnerProfile.defaultAvatar : avatar
        let cleanColor = colorHex.isEmpty ? LearnerProfile.defaultColor : colorHex
        let newId = "p_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let profile = LearnerProfile(
            id: newId,
            name: cleanName,
            avatar: cleanAvatar,
            colorHex: cleanColor,
            kind: kind,
            createdAtMs: Int64(now.timeIntervalSince1970 * 1000)
        )
        defaults.set(kind.defaultDailyGoal, forKey: Keys.dailyGoal(for: newId))
        defaults.set(DictionaryMode.tjEn.rawValue, forKey: Keys.studyMode(for: newId))
        ensureSenderTag(for: newId)
        profiles.append(profile)
        if switchToNew {
            switchProfile(to: newId, now: now)
        }
        return profile
    }

    func updateProfile(
        id: String,
        name: String,
        avatar: String,
        colorHex: String,
        kind: ProfileKind
    ) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        let cleanName = trimmed.isEmpty ? LearnerProfile.defaultName : trimmed
        profiles = profiles.map { existing in
            guard existing.id == id else { return existing }
            return LearnerProfile(
                id: existing.id,
                name: cleanName,
                avatar: avatar.isEmpty ? existing.avatar : avatar,
                colorHex: colorHex.isEmpty ? existing.colorHex : colorHex,
                kind: kind,
                createdAtMs: existing.createdAtMs
            )
        }
    }

    func switchProfile(to id: String, now: Date = .now) {
        guard let target = profiles.first(where: { $0.id == id }) else { return }
        guard id == activeProfile.id || studyPlan == .pro || (activeProfile.isChild && target.kind == .adult) else { return }
        activeProfileId = id
        lastProfileSwitchEpoch = now.timeIntervalSince1970
        reloadActiveProfileSettings()
    }

    func recordProfileConfirmed(now: Date = .now) {
        lastProfileSwitchEpoch = now.timeIntervalSince1970
    }

    @discardableResult
    func deleteProfile(id: String, now: Date = .now) -> Bool {
        guard profiles.count > 1, profiles.contains(where: { $0.id == id }) else { return false }
        profiles.removeAll { $0.id == id }
        clearScopedKeys(for: id)
        profileStats.removeValue(forKey: id)
        containersByProfile.removeValue(forKey: id)
        Self.deleteStoreFiles(for: id)
        if activeProfileId == id || !profiles.contains(where: { $0.id == activeProfileId }) {
            activeProfileId = profiles[0].id
            lastProfileSwitchEpoch = now.timeIntervalSince1970
            reloadActiveProfileSettings()
        }
        return true
    }

    func updateProfileStats(_ snapshot: ProfileStatsSnapshot) {
        profileStats[snapshot.profileId] = snapshot
    }

    func profileSettingsBackup(for profileId: String) -> FavoritesBackup.ProfileSettingsBackup {
        let profile = profiles.first(where: { $0.id == profileId }) ?? LearnerProfile.defaultProfile()
        let isDef = profileId == LearnerProfile.defaultProfileId
        let studyRaw = defaults.string(forKey: Keys.studyMode(for: profileId))
            ?? (isDef ? defaults.string(forKey: Keys.studyMode) : nil)
            ?? DictionaryMode.tjEn.rawValue
        let scopedGoal = defaults.integer(forKey: Keys.dailyGoal(for: profileId))
        let fallbackGoal = isDef ? defaults.integer(forKey: Keys.dailyGoal) : 0
        let goal = scopedGoal > 0 ? scopedGoal : (fallbackGoal > 0 ? fallbackGoal : profile.kind.defaultDailyGoal)
        var backup = FavoritesBackup.ProfileSettingsBackup(studyMode: studyRaw, dailyGoal: goal)
        var reports: [String: Data] = [:]
        for mode in DictionaryMode.allCases where mode.supportsEnglishPractice {
            guard let data = defaults.data(forKey: practiceKey(profileId, mode)),
                  let state = try? JSONDecoder().decode(PracticeState.self, from: data),
                  let report = state.report else { continue }
            reports[mode.rawValue] = try? JSONEncoder().encode(report)
        }
        // Drafts contain learner text. Keep them local to this installation.
        backup.practiceReports = reports
        return backup
    }

    @discardableResult
    func upsertImportedProfile(
        _ incoming: LearnerProfile,
        settingsBackup: FavoritesBackup.ProfileSettingsBackup,
        makeActive: Bool = false
    ) -> LearnerProfile? {
        let target: LearnerProfile
        let match = profiles.firstIndex { $0.id == incoming.id }
            ?? profiles.firstIndex { $0.name.caseInsensitiveCompare(incoming.name) == .orderedSame }
        if studyPlan != .pro, let match, profiles[match].id != activeProfile.id { return nil }
        let singleSlot = studyPlan != .pro && profiles.count == 1
        if let idx = match ?? (singleSlot ? 0 : nil) {
            let existing = profiles[idx]
            let merged = LearnerProfile(
                id: existing.id,
                name: incoming.name.isEmpty ? existing.name : incoming.name,
                avatar: incoming.avatar.isEmpty ? existing.avatar : incoming.avatar,
                colorHex: incoming.colorHex.isEmpty ? existing.colorHex : incoming.colorHex,
                kind: incoming.kind,
                createdAtMs: existing.createdAtMs
            )
            profiles[idx] = merged
            target = merged
        } else if profiles.count < studyPlan.profileLimit {
            profiles.append(incoming)
            target = incoming
        } else {
            return nil
        }

        let modeVal = DictionaryMode(rawValue: settingsBackup.studyMode) ?? .tjEn
        defaults.set(modeVal.rawValue, forKey: Keys.studyMode(for: target.id))
        if target.id == LearnerProfile.defaultProfileId {
            defaults.set(modeVal.rawValue, forKey: Keys.studyMode)
        }
        let goalVal = settingsBackup.dailyGoal > 0 ? settingsBackup.dailyGoal : target.kind.defaultDailyGoal
        defaults.set(goalVal, forKey: Keys.dailyGoal(for: target.id))
        if target.id == LearnerProfile.defaultProfileId {
            defaults.set(goalVal, forKey: Keys.dailyGoal)
        }
        for mode in DictionaryMode.allCases where mode.supportsEnglishPractice {
            guard let bytes = settingsBackup.practiceReports?[mode.rawValue],
                  let report = try? JSONDecoder().decode(DiagnosticReport.self, from: bytes),
                  let data = try? JSONEncoder().encode(PracticeState(report: report)) else { continue }
            let key = practiceKey(target.id, mode)
            // A merge must never overwrite a newer session on this device.
            if defaults.data(forKey: key) == nil { defaults.set(data, forKey: key) }
        }
        if makeActive && studyPlan == .pro {
            activeProfileId = target.id
        }
        ensureSenderTag(for: target.id)
        reloadActiveProfileSettings()
        return target
    }

    private func clearScopedKeys(for profileId: String) {
        defaults.removeObject(forKey: Keys.studyMode(for: profileId))
        defaults.removeObject(forKey: Keys.dailyGoal(for: profileId))
        defaults.removeObject(forKey: Keys.placementLevel(for: profileId))
        defaults.removeObject(forKey: Keys.placementCeilingFreq(for: profileId))
        defaults.removeObject(forKey: Keys.placementBaselineWords(for: profileId))
        defaults.removeObject(forKey: Keys.hasCompletedPlacement(for: profileId))
        for m in DictionaryMode.allCases {
            defaults.removeObject(forKey: practiceKey(profileId, m))
            defaults.removeObject(forKey: Keys.placementLevel(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.placementCeilingFreq(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.placementBaselineWords(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.hasCompletedPlacement(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticGrammarLevel(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticVocabLevel(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticListeningLevel(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticIeltsHigh(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticTestedOutGrammarUnitIds(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticWeakGrammarUnitIds(for: profileId, mode: m))
            defaults.removeObject(forKey: Keys.diagnosticVocabFloorRank(for: profileId, mode: m))
        }
        defaults.removeObject(forKey: Keys.senderTag(for: profileId))
        defaults.removeObject(forKey: Keys.showNameOnShareCards(for: profileId))
        defaults.removeObject(forKey: Keys.streakShieldsAvailable(for: profileId))
        defaults.removeObject(forKey: Keys.deletedFavoriteIds(for: profileId))
        defaults.removeObject(forKey: Keys.recentGrammarFsrsItemIds(for: profileId))
        defaults.removeObject(forKey: fluencyCheckpointKey(for: profileId))
        defaults.removeObject(forKey: fluencyIncarnationKey(for: profileId))
    }

    // MARK: - Per-Profile SwiftData ModelContainer & Cloud/File Backup

    var activeModelContainer: ModelContainer? {
        try? modelContainer(for: activeProfile.id)
    }

    /// Identity only: a validation must never open, create or reconcile a store.
    func registeredModelContainerID(for profileId: String) -> ObjectIdentifier? {
        containersByProfile[profileId].map { ObjectIdentifier($0) }
    }

    /// Read-only observation of actual raw registry and existing cached
    /// configurations. Never lazily opens, creates or reconciles a store.
    func qualifiedStoreRegistrationObservation() -> QualifiedStoreRegistrationObservation {
        let cached = containersByProfile.map { entry -> QualifiedStoreCachedConfiguration in
            let configurations = entry.value.configurations
            let configuration = configurations.count == 1 ? configurations.first : nil
            return .init(profileID: entry.key, containerID: ObjectIdentifier(entry.value),
                url: configuration?.url, persistent: configuration?.isStoredInMemoryOnly == false)
        }.sorted { $0.profileID.utf8.lexicographicallyPrecedes($1.profileID.utf8) }
        return .init(settingsID: ObjectIdentifier(self),
            rawProfiles: defaults.object(forKey: Keys.profilesData) as? Data,
            rawActiveID: defaults.object(forKey: Keys.activeProfileId) as? String,
            observedProfiles: profiles, observedActiveID: activeProfileId, activation: savedWordActivation,
            applicationSupportRoot: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            cached: cached)
    }

    func modelContainer(for profileId: String) throws -> ModelContainer {
        if let cached = containersByProfile[profileId] {
            return cached
        }
        let schema = Schema([
            FavoriteItem.self,
            HistoryItem.self,
            FlashcardProgress.self,
            DailyStudyLog.self,
            WeeklyChallengeRecord.self,
            LeaderboardPeerEntry.self,
            CoinTransactionRecord.self,
            WeeklyHabitRecord.self,
            GrammarTopicProgressRecord.self,
            GrammarTestAttemptRecord.self,
            ErrorEventRecord.self,
            ReaderDocumentRecord.self,
            MediaLessonProgressRecord.self,
            ChunkCardRecord.self,
            GradedStoryProgressRecord.self,
        ])
        let container: ModelContainer
        if profileId == LearnerProfile.defaultProfileId {
            container = try ModelContainer(for: schema)
        } else {
            let url = Self.storeURL(for: profileId)
            let config = ModelConfiguration(schema: schema, url: url)
            container = try ModelContainer(for: schema, configurations: [config])
        }
        try Self.reconcileDiagnosticPasses(in: container.mainContext)
        containersByProfile[profileId] = container
        return container
    }

    static func reconcileDiagnosticPasses(in context: ModelContext) throws {
        let topics = try context.fetch(FetchDescriptor<GrammarTopicProgressRecord>(
            predicate: #Predicate { $0.testedOut == true }
        ))
        guard !topics.isEmpty else { return }
        let attempts = try context.fetch(FetchDescriptor<GrammarTestAttemptRecord>())
        let earned = Set(attempts.filter { $0.scope == "topic" && $0.passed && $0.totalCount > 0 }.map(\.targetId))
        for topic in topics {
            topic.testedOut = false
            if topic.bestScorePct == 0 && !earned.contains(topic.topicId) {
                topic.passed = false
            }
        }
        try context.save()
    }

    static func learningDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("TajikDictionary/learning", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func storeURL(for profileId: String) -> URL {
        let safe = profileId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return learningDirectoryURL().appendingPathComponent("learning_\(safe).store")
    }

    static func deleteStoreFiles(for profileId: String) {
        guard profileId != LearnerProfile.defaultProfileId else { return }
        let base = storeURL(for: profileId)
        for suffix in ["", "-wal", "-shm"] {
            let target = URL(fileURLWithPath: base.path + suffix)
            try? FileManager.default.removeItem(at: target)
        }
    }

    /// Return only the requested file. A failed query must never look like an empty profile.
    func exportAllProfilesData() throws -> Data {
        var entries: [FavoritesBackup.ProfileEntryBackup] = []
        for profile in profiles {
            let container = try modelContainer(for: profile.id)
            guard !container.mainContext.hasChanges else { throw CocoaError(.fileWriteUnknown) }
            let ctx = ModelContext(container)
            ctx.autosaveEnabled = false
            let favs = try ctx.fetch(FetchDescriptor<FavoriteItem>())
            let cards = try ctx.fetch(FetchDescriptor<FlashcardProgress>())
            let logs = try ctx.fetch(FetchDescriptor<DailyStudyLog>())
            let weeklyRecords = try ctx.fetch(FetchDescriptor<WeeklyChallengeRecord>())
                .sorted { $0.weekKey < $1.weekKey }
            let favRecords = favs.map { item in
                FavoritesBackup.Record(
                    entryId: item.entryId,
                    lang: item.lang,
                    headword: item.headword,
                    preview: item.preview,
                    addedAt: Int64(item.addedAt.timeIntervalSince1970 * 1000)
                )
            }
            let cardRecords = cards.map { item in
                FavoritesBackup.FlashcardRecord(
                    entryId: item.entryId,
                    lang: item.lang,
                    headword: item.headword,
                    preview: item.preview,
                    repetitions: item.repetitions,
                    intervalDays: item.intervalDays,
                    easeFactor: item.easeFactor,
                    nextReviewAt: Int64(item.nextReviewAt.timeIntervalSince1970 * 1000),
                    masteryStage: item.masteryStage,
                    stabilityDays: item.stabilityDays,
                    lapses: item.lapses,
                    lastReviewedAt: item.lastReviewedAt.map { Int64($0.timeIntervalSince1970 * 1000) },
                    isKnownSkipped: item.isKnownSkipped,
                    difficulty: item.difficulty,
                    vocabState: item.vocabState,
                    recognitionReps: item.recognitionReps,
                    productionReps: item.productionReps,
                    contextReps: item.contextReps,
                    listeningReps: item.listeningReps,
                    formReps: item.formReps,
                    collocationReps: item.collocationReps,
                    calibratedGuesses: item.calibratedGuesses,
                    overconfidentErrors: item.overconfidentErrors
                )
            }
            let logRecords = logs.map { item in
                FavoritesBackup.DailyLogRecord(
                    dateKey: item.dateKey,
                    wordsReviewed: item.wordsReviewed,
                    wordsLearned: item.wordsLearned,
                    xpEarned: item.xpEarned,
                    roundsCompleted: item.roundsCompleted,
                    studySeconds: item.studySeconds,
                    correctReviews: item.correctReviews
                )
            }
            let weeklyBackupRecords = weeklyRecords.map { item in
                FavoritesBackup.WeeklyChallengeRecordBackup(
                    weekKey: item.weekKey,
                    bestScore: item.bestScore,
                    bestAccuracy: item.bestAccuracy,
                    attempts: item.attempts,
                    bestStreakDays: item.bestStreakDays,
                    bestWeeklyXp: item.bestWeeklyXp,
                    lastPlayedAt: Int64(item.lastPlayedAt.timeIntervalSince1970 * 1000),
                    sprintXpClaimed: item.sprintXpClaimed,
                    explorerXpClaimed: item.explorerXpClaimed,
                    habitXpClaimed: item.habitXpClaimed,
                    shieldGranted: item.shieldGranted
                )
            }
            entries.append(
                FavoritesBackup.ProfileEntryBackup(
                    profile: profile,
                    settings: profileSettingsBackup(for: profile.id),
                    favorites: favRecords,
                    flashcards: cardRecords,
                    dailyLogs: logRecords,
                    weeklyChallenges: weeklyBackupRecords,
                    deletedFavoriteIds: deletedFavoriteIds(for: profile.id).sorted()
                )
            )
        }
        return try FavoritesBackup.encodeProfiles(profiles: entries, activeProfileId: activeProfile.id)
    }

    /// Imports either a multi-profile `ProfileBackup v1` JSON or a legacy single-profile backup (v1/v2).
    /// Returns total number of favorite + flashcard records imported across all profiles.
    @discardableResult
    func importProfilesBackup(
        from data: Data,
        resolve: @MainActor (Int64, String, String, String) async throws -> Int64
    ) async throws -> Int {
        // Resolve before mutating any profile. An old numeric ID can now belong to another word.
        @MainActor func resolved(_ favorites: [FavoritesBackup.Record], _ cards: [FavoritesBackup.FlashcardRecord])
            async throws -> ([FavoritesBackup.Record], [FavoritesBackup.FlashcardRecord]) {
            var favorites = favorites
            var cards = cards
            for i in favorites.indices {
                let item = favorites[i]
                favorites[i].entryId = try await resolve(item.entryId, item.lang, item.headword, item.preview)
            }
            for i in cards.indices {
                let item = cards[i]
                cards[i].entryId = try await resolve(item.entryId, item.lang, item.headword, item.preview)
            }
            return (favorites, cards)
        }
        let jsonText = String(data: data, encoding: .utf8) ?? ""
        let isMultiFormat = jsonText.contains("\"profiles\"")
        if !isMultiFormat {
            let full = try FavoritesBackup.decodeFull(from: data)
            guard let ctx = activeModelContainer?.mainContext else { return 0 }
            let (favorites, cards) = try await resolved(full.favorites, full.flashcards)
            try Task.checkCancellation()
            invalidateSavedWordRoutes()
            let count = Self.importRecords(
                into: ctx,
                favorites: favorites,
                flashcards: cards,
                dailyLogs: full.dailyLogs,
                weeklyChallenges: []
            )
            refreshStats(for: activeProfile.id, context: ctx)
            return count
        }

        let multi = try FavoritesBackup.decodeProfiles(from: data)
        var records: [([FavoritesBackup.Record], [FavoritesBackup.FlashcardRecord])] = []
        for entry in multi.profiles {
            let live = entry.favorites.filter { !entry.deletedFavoriteIds.contains($0.entryId) }
            records.append(try await resolved(live, entry.flashcards))
        }
        try Task.checkCancellation()
        guard multi.profiles.count <= studyPlan.profileLimit else { throw ProfileImportError.needsPro }
        invalidateSavedWordRoutes()
        var totalImported = 0
        for (index, entry) in multi.profiles.enumerated() {
            let makeActive = entry.profile.id == multi.activeProfileId
            guard let targetProfile = upsertImportedProfile(
                entry.profile,
                settingsBackup: entry.settings,
                makeActive: makeActive
            ) else { throw ProfileImportError.needsPro }
            let ctx = try modelContainer(for: targetProfile.id).mainContext
            let tombstones = mergeDeletedFavoriteIds(entry.deletedFavoriteIds, profileId: targetProfile.id)
            if !tombstones.isEmpty {
                let existingFavs = (try? ctx.fetch(FetchDescriptor<FavoriteItem>())) ?? []
                for fav in existingFavs where tombstones.contains(fav.entryId) {
                    ctx.delete(fav)
                }
            }
            let liveFavorites = records[index].0.filter { !tombstones.contains($0.entryId) }
            totalImported += Self.importRecords(
                into: ctx,
                favorites: liveFavorites,
                flashcards: records[index].1,
                dailyLogs: entry.dailyLogs,
                weeklyChallenges: entry.weeklyChallenges
            )
            refreshStats(for: targetProfile.id, context: ctx)
        }
        reloadActiveProfileSettings()
        return totalImported
    }

    private static let familyLexicon: LexiconStats = {
        guard let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite"),
              let database = try? SQLiteDatabase(path: url.path) else { return .fallback }
        return (try? DictionaryRepository.readLexiconStats(from: database)) ?? .fallback
    }()

    func refreshStats(for profileId: String, context: ModelContext) {
        let cards = (try? context.fetch(FetchDescriptor<FlashcardProgress>())) ?? []
        let logs = (try? context.fetch(FetchDescriptor<DailyStudyLog>())) ?? []
        let cfg = profileSettingsBackup(for: profileId)
        let placementLvl = cfg.placementLevel.flatMap(CefrLevel.init(rawValue:))
        let summary = WordGameEngine.computeSummary(
            progress: cards.map(\.snapshot),
            logs: logs.map(\.snapshot),
            dailyGoal: cfg.dailyGoal,
            lexiconStats: Self.familyLexicon,
            placementLevel: placementLvl,
            placementBaselineWords: cfg.placementBaselineWords
        )
        let latestKey = logs.filter { $0.wordsReviewed > 0 }.map(\.dateKey).max()
        // Week snapshot for the Family board (WEEKLY_CHALLENGES.md §7); absent record means no
        // ranked attempt yet this week.
        let currentWeekKey = WeeklyChallengeEngine.week(for: .now).key
        let weeklyRecord = WeeklyChallengeStore.current(context, weekKey: currentWeekKey)
        updateProfileStats(
            ProfileStatsSnapshot(
                profileId: profileId,
                currentStreakDays: summary.currentStreakDays,
                longestStreakDays: summary.longestStreakDays,
                totalXp: summary.totalXp,
                masteredCount: summary.masteredCount,
                knownWordsCount: summary.estimatedKnownWords,
                todayReviewed: summary.todayReviewed,
                dailyGoal: summary.dailyGoal,
                cefrCode: summary.cefrLevel.rawValue,
                lastActiveDateKey: latestKey,
                weeklyWeekKey: currentWeekKey,
                weeklyScore: weeklyRecord?.bestScore ?? 0,
                weeklyAccuracy: weeklyRecord?.bestAccuracy ?? 0,
                weeklyXp: weeklyRecord?.bestWeeklyXp ?? 0
            )
        )
    }

    private static func importRecords(
        into modelContext: ModelContext,
        favorites: [FavoritesBackup.Record],
        flashcards: [FavoritesBackup.FlashcardRecord],
        dailyLogs: [FavoritesBackup.DailyLogRecord],
        weeklyChallenges: [FavoritesBackup.WeeklyChallengeRecordBackup] = []
    ) -> Int {
        for record in favorites {
            let targetId = record.entryId
            let existing = (try? modelContext.fetch(
                FetchDescriptor<FavoriteItem>(predicate: #Predicate { $0.entryId == targetId })
            ))?.first
            let incomingDate = Date(timeIntervalSince1970: Double(record.addedAt) / 1000.0)
            if let existing {
                existing.lang = record.lang
                existing.headword = record.headword
                existing.preview = record.preview
                if incomingDate < existing.addedAt {
                    existing.addedAt = incomingDate
                }
            } else {
                modelContext.insert(FavoriteItem(
                    entryId: record.entryId,
                    lang: record.lang,
                    headword: record.headword,
                    preview: record.preview,
                    addedAt: incomingDate
                ))
            }
        }
        for card in flashcards {
            let targetId = card.entryId
            let existing = (try? modelContext.fetch(
                FetchDescriptor<FlashcardProgress>(predicate: #Predicate { $0.entryId == targetId })
            ))?.first
            let nextDate = Date(timeIntervalSince1970: Double(card.nextReviewAt) / 1000.0)
            let lastDate = card.lastReviewedAt.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
            if let existing {
                let incomingLast = card.lastReviewedAt ?? 0
                let existingLast = existing.lastReviewedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
                let incomingWinsTemporal = incomingLast > existingLast
                    || (incomingLast == existingLast && (card.masteryStage > existing.masteryStage || card.stabilityDays > existing.stabilityDays))
                if incomingWinsTemporal {
                    existing.stabilityDays = card.stabilityDays
                    existing.difficulty = card.difficulty
                    existing.intervalDays = card.intervalDays
                    existing.easeFactor = card.easeFactor
                    existing.nextReviewAt = nextDate
                    existing.lastReviewedAt = lastDate ?? existing.lastReviewedAt
                    existing.vocabState = card.vocabState
                }
                existing.repetitions = max(existing.repetitions, card.repetitions)
                existing.masteryStage = max(existing.masteryStage, card.masteryStage)
                existing.lapses = max(existing.lapses, card.lapses)
                existing.recognitionReps = max(existing.recognitionReps, card.recognitionReps)
                existing.productionReps = max(existing.productionReps, card.productionReps)
                existing.contextReps = max(existing.contextReps, card.contextReps)
                existing.listeningReps = max(existing.listeningReps, card.listeningReps)
                existing.formReps = max(existing.formReps, card.formReps)
                existing.collocationReps = max(existing.collocationReps, card.collocationReps)
                existing.calibratedGuesses = max(existing.calibratedGuesses, card.calibratedGuesses)
                existing.overconfidentErrors = max(existing.overconfidentErrors, card.overconfidentErrors)
                existing.isKnownSkipped = existing.isKnownSkipped || card.isKnownSkipped
                if existing.vocabState != VocabState.suspended.rawValue &&
                    existing.stabilityDays >= 21.0 &&
                    (existing.productionReps >= 1 || existing.contextReps >= 1) {
                    existing.vocabState = VocabState.known.rawValue
                }
            } else {
                modelContext.insert(FlashcardProgress(
                    entryId: card.entryId,
                    lang: card.lang,
                    headword: card.headword,
                    preview: card.preview,
                    repetitions: card.repetitions,
                    intervalDays: card.intervalDays,
                    easeFactor: card.easeFactor,
                    nextReviewAt: nextDate,
                    masteryStage: card.masteryStage,
                    stabilityDays: card.stabilityDays,
                    lapses: card.lapses,
                    lastReviewedAt: lastDate,
                    isKnownSkipped: card.isKnownSkipped,
                    difficulty: card.difficulty,
                    vocabState: card.vocabState,
                    recognitionReps: card.recognitionReps,
                    productionReps: card.productionReps,
                    contextReps: card.contextReps,
                    listeningReps: card.listeningReps,
                    formReps: card.formReps,
                    collocationReps: card.collocationReps,
                    calibratedGuesses: card.calibratedGuesses,
                    overconfidentErrors: card.overconfidentErrors
                ))
            }
        }
        for log in dailyLogs {
            let key = log.dateKey
            let existing = (try? modelContext.fetch(
                FetchDescriptor<DailyStudyLog>(predicate: #Predicate { $0.dateKey == key })
            ))?.first
            if let existing {
                existing.wordsReviewed = max(existing.wordsReviewed, log.wordsReviewed)
                existing.wordsLearned = max(existing.wordsLearned, log.wordsLearned)
                existing.xpEarned = max(existing.xpEarned, log.xpEarned)
                existing.roundsCompleted = max(existing.roundsCompleted, log.roundsCompleted)
                existing.studySeconds = max(existing.studySeconds, log.studySeconds)
                existing.correctReviews = max(existing.correctReviews, log.correctReviews)
            } else {
                modelContext.insert(DailyStudyLog(
                    dateKey: log.dateKey,
                    wordsReviewed: log.wordsReviewed,
                    wordsLearned: log.wordsLearned,
                    xpEarned: log.xpEarned,
                    roundsCompleted: log.roundsCompleted,
                    studySeconds: log.studySeconds,
                    correctReviews: log.correctReviews
                ))
            }
        }
        // Weekly challenges are merged field-by-field: importing a backup must never lower an
        // existing best result or revoke an already claimed quest.
        for weekly in weeklyChallenges {
            let weekKey = weekly.weekKey
            let existing = (try? modelContext.fetch(
                FetchDescriptor<WeeklyChallengeRecord>(predicate: #Predicate { $0.weekKey == weekKey })
            ))?.first
            let importedLastPlayedAt = Date(timeIntervalSince1970: Double(weekly.lastPlayedAt) / 1000.0)
            if let existing {
                if weekly.bestScore > existing.bestScore
                    || (weekly.bestScore == existing.bestScore && weekly.bestAccuracy > existing.bestAccuracy) {
                    existing.bestScore = weekly.bestScore
                    existing.bestAccuracy = weekly.bestAccuracy
                }
                existing.attempts = max(existing.attempts, weekly.attempts)
                existing.bestStreakDays = max(existing.bestStreakDays, weekly.bestStreakDays)
                existing.bestWeeklyXp = max(existing.bestWeeklyXp, weekly.bestWeeklyXp)
                existing.lastPlayedAt = max(existing.lastPlayedAt, importedLastPlayedAt)
                existing.sprintXpClaimed = existing.sprintXpClaimed || weekly.sprintXpClaimed
                existing.explorerXpClaimed = existing.explorerXpClaimed || weekly.explorerXpClaimed
                existing.habitXpClaimed = existing.habitXpClaimed || weekly.habitXpClaimed
                existing.shieldGranted = existing.shieldGranted || weekly.shieldGranted
            } else {
                modelContext.insert(WeeklyChallengeRecord(
                    weekKey: weekly.weekKey,
                    bestScore: weekly.bestScore,
                    bestAccuracy: weekly.bestAccuracy,
                    attempts: weekly.attempts,
                    bestStreakDays: weekly.bestStreakDays,
                    bestWeeklyXp: weekly.bestWeeklyXp,
                    lastPlayedAt: importedLastPlayedAt,
                    sprintXpClaimed: weekly.sprintXpClaimed,
                    explorerXpClaimed: weekly.explorerXpClaimed,
                    habitXpClaimed: weekly.habitXpClaimed,
                    shieldGranted: weekly.shieldGranted
                ))
            }
        }
        try? modelContext.save()
        return favorites.count + flashcards.count
    }

}

/// Verified activity kinds eligible for local milestone credit via durable receipts.
enum QualifiedPracticeActivity: String, Codable, Equatable {
    case wordGame = "word_game"
    case lookupToUse = "lookup_to_use"
    case grammar = "grammar"
    case fluency = "fluency"
}

/// Durable receipt emitted only after a committed learning transaction or verified save.
/// Non-WordGame activities never count from unconfirmed UI callbacks or imported totals.
struct QualifiedPracticeReceipt: Codable, Equatable {
    let receiptID: String
    let activityKind: QualifiedPracticeActivity
    let ownerID: String
    let itemID: Int64
    let unaided: Bool
    let completedAtEpochMs: Int64
    let localDayKey: String
    let isoWeekKey: String
    var verifiedDurable: Bool = true

    func isValid(for expectedOwnerID: String) -> Bool {
        verifiedDurable && !receiptID.isEmpty && receiptID.count <= 128 &&
            ownerID == expectedOwnerID && !ownerID.isEmpty &&
            itemID > 0 && completedAtEpochMs > 0 &&
            localDayKey.count == 10 && isoWeekKey.contains("-W")
    }
}

/// Local receipts only. A repeat of an already completed card cannot add another item.
/// The calendar day and ISO week use the device time zone, including DST changes.
struct PracticeMilestones: Codable, Equatable {
    static let goalLadder = [5, 10, 15, 25, 35, 50]
    static let maxAppliedReceipts = 64
    static let maxPendingReceipts = 32

    enum CodingKeys: String, CodingKey {
        case day, weekDays, until, items, independent, goal, previous
        case lastObservedEpochMs, missedSessions, missedDays, appliedReceiptIDs, appliedReceiptOrder, pendingReceipts
    }

    struct Counts: Codable, Equatable {
        var completed = 0
        var independent = 0
    }

    var day: Date
    var weekDays = 0
    var until: Date = .distantPast
    var items: Set<Int64> = []
    var independent = 0
    var goal: Int
    var previous: [Counts] = []
    var lastObservedEpochMs: Int64 = 0
    var missedSessions: Int = 0
    var missedDays: Int = 0
    var appliedReceiptIDs: Set<String> = []
    var appliedReceiptOrder: [String] = []
    var pendingReceipts: [QualifiedPracticeReceipt] = []

    init(day: Date, weekDays: Int = 0, until: Date = .distantPast, items: Set<Int64> = [],
         independent: Int = 0, goal: Int, previous: [Counts] = [], lastObservedEpochMs: Int64 = 0,
         missedSessions: Int = 0, missedDays: Int = 0, appliedReceiptIDs: Set<String> = [],
         appliedReceiptOrder: [String] = [], pendingReceipts: [QualifiedPracticeReceipt] = []) {
        self.day = day
        self.weekDays = weekDays
        self.until = until
        self.items = items
        self.independent = independent
        self.goal = goal
        self.previous = previous
        self.lastObservedEpochMs = lastObservedEpochMs
        self.missedSessions = missedSessions
        self.missedDays = missedDays
        self.appliedReceiptIDs = appliedReceiptIDs
        self.appliedReceiptOrder = appliedReceiptOrder.isEmpty ? appliedReceiptIDs.sorted() : appliedReceiptOrder.filter { appliedReceiptIDs.contains($0) }
        self.pendingReceipts = pendingReceipts
    }

    /// Backward-compatible decoder supporting legacy 7-field JSON payloads in UserDefaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try c.decode(Date.self, forKey: .day)
        weekDays = try c.decodeIfPresent(Int.self, forKey: .weekDays) ?? 0
        until = try c.decodeIfPresent(Date.self, forKey: .until) ?? .distantPast
        items = try c.decodeIfPresent(Set<Int64>.self, forKey: .items) ?? []
        independent = try c.decodeIfPresent(Int.self, forKey: .independent) ?? 0
        goal = try c.decode(Int.self, forKey: .goal)
        previous = try c.decodeIfPresent([Counts].self, forKey: .previous) ?? []
        lastObservedEpochMs = try c.decodeIfPresent(Int64.self, forKey: .lastObservedEpochMs) ?? 0
        missedSessions = try c.decodeIfPresent(Int.self, forKey: .missedSessions) ?? 0
        missedDays = try c.decodeIfPresent(Int.self, forKey: .missedDays) ?? 0
        appliedReceiptIDs = try c.decodeIfPresent(Set<String>.self, forKey: .appliedReceiptIDs) ?? []
        let decodedOrder = try c.decodeIfPresent([String].self, forKey: .appliedReceiptOrder) ?? []
        appliedReceiptOrder = decodedOrder.isEmpty ? appliedReceiptIDs.sorted() : decodedOrder.filter { appliedReceiptIDs.contains($0) }
        pendingReceipts = try c.decodeIfPresent([QualifiedPracticeReceipt].self, forKey: .pendingReceipts) ?? []
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        return calendar
    }

    // Store a civil day as a UTC date so changing offset cannot reopen the same date.
    private static var civilCalendar: Calendar {
        var value = Calendar(identifier: .iso8601)
        value.timeZone = TimeZone(secondsFromGMT: 0)!
        return value
    }

    static func localDay(_ now: Date) -> Date {
        let local = calendar
        let shifted = now.addingTimeInterval(Double(local.timeZone.secondsFromGMT(for: now)))
        return civilCalendar.startOfDay(for: shifted)
    }

    static func localDayKey(_ now: Date) -> String {
        let d = localDay(now)
        let comps = civilCalendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    static func isoWeekKey(_ now: Date) -> String {
        let d = localDay(now)
        let comps = civilCalendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
        return String(format: "%04d-W%02d", comps.yearForWeekOfYear ?? 0, comps.weekOfYear ?? 0)
    }

    var valid: Bool {
        (1...7).contains(weekDays) && Self.civilCalendar.startOfDay(for: day) == day &&
            weekDays <= (Self.civilCalendar.component(.weekday, from: day) + 5) % 7 + 1 && goal > 0 && (1...50).contains(items.count) &&
            items.allSatisfy { $0 > 0 } && (0...items.count).contains(independent) &&
            previous.count <= 2 && previous.allSatisfy {
                (1...50).contains($0.completed) && (0...$0.completed).contains($0.independent)
            }
    }

    mutating func record(now: Date, id: Int64, unaided: Bool, target: Int) {
        let cal = Self.civilCalendar
        let today = Self.localDay(now)
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded(.down))
        guard id > 0, target > 0, today >= day, nowMs > 0 else { return }
        // Monotonic floor prevents backward clock skew from re-granting or extending expiry.
        if lastObservedEpochMs > 0 && nowMs < lastObservedEpochMs { return }
        let fresh = today > day
        guard fresh || (items.count < 50 && !items.contains(id)) else { return }
        let dayGap = Int((today.timeIntervalSince(day) / 86_400).rounded())
        if target != goal || dayGap > 1 {
            previous = []
        } else if fresh && !items.isEmpty {
            previous = Array((previous + [Counts(completed: items.count, independent: independent)]).suffix(2))
        }
        if dayGap > 1 { missedDays += dayGap - 1 }
        if !cal.isDate(day, equalTo: today, toGranularity: .weekOfYear) { weekDays = 0 }
        let thirdDay = (fresh || items.isEmpty) && weekDays == 2
        if fresh || items.isEmpty { weekDays += 1 }
        if fresh { items = []; independent = 0 }
        goal = target
        day = today
        items.insert(id)
        if unaided { independent += 1 }
        if thirdDay || items.count == 50 { until = max(until, now.addingTimeInterval(86_400)) }
        lastObservedEpochMs = max(lastObservedEpochMs, nowMs)
    }

    /// Enqueues a durable receipt before milestone projection so crashes can replay safely.
    mutating func enqueuePendingReceipt(_ receipt: QualifiedPracticeReceipt, expectedOwnerID: String) {
        guard receipt.isValid(for: expectedOwnerID),
              !appliedReceiptIDs.contains(receipt.receiptID),
              !pendingReceipts.contains(where: { $0.receiptID == receipt.receiptID }) else { return }
        pendingReceipts.append(receipt)
        if pendingReceipts.count > Self.maxPendingReceipts {
            pendingReceipts.removeFirst(pendingReceipts.count - Self.maxPendingReceipts)
        }
    }

    /// Replays all pending receipts idempotently by receiptID.
    mutating func replayPendingReceipts(expectedOwnerID: String, target: Int) {
        let queue = pendingReceipts
        pendingReceipts = []
        for receipt in queue {
            _ = applyQualifiedReceipt(receipt, expectedOwnerID: expectedOwnerID, target: target)
        }
    }

    @discardableResult
    mutating func applyQualifiedReceipt(_ receipt: QualifiedPracticeReceipt, expectedOwnerID: String, target: Int) -> Bool {
        guard receipt.isValid(for: expectedOwnerID),
              !appliedReceiptIDs.contains(receipt.receiptID) else { return false }
        if lastObservedEpochMs > 0 && receipt.completedAtEpochMs < lastObservedEpochMs { return false }
        let date = Date(timeIntervalSince1970: Double(receipt.completedAtEpochMs) / 1000.0)
        guard Self.localDay(date) >= day,
              receipt.localDayKey == Self.localDayKey(date),
              receipt.isoWeekKey == Self.isoWeekKey(date) else { return false }
        record(now: date, id: receipt.itemID, unaided: receipt.unaided, target: target)
        appliedReceiptIDs.insert(receipt.receiptID)
        appliedReceiptOrder.append(receipt.receiptID)
        while appliedReceiptOrder.count > Self.maxAppliedReceipts {
            let evicted = appliedReceiptOrder.removeFirst()
            appliedReceiptIDs.remove(evicted)
        }
        missedSessions = 0
        lastObservedEpochMs = max(lastObservedEpochMs, receipt.completedAtEpochMs)
        return true
    }

    mutating func observeClock(nowEpochMs: Int64) {
        guard nowEpochMs > 0 else { return }
        lastObservedEpochMs = max(lastObservedEpochMs, nowEpochMs)
    }

    mutating func recordMissedPlannedSession(nowEpochMs: Int64) {
        guard nowEpochMs > 0, lastObservedEpochMs == 0 || nowEpochMs >= lastObservedEpochMs else { return }
        lastObservedEpochMs = max(lastObservedEpochMs, nowEpochMs)
        missedSessions = min(missedSessions + 1, 99)
    }

    mutating func observeCalendarDays(now: Date) {
        let today = Self.localDay(now)
        let nowMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded(.down))
        guard today > day, nowMs > 0, lastObservedEpochMs == 0 || nowMs >= lastObservedEpochMs else { return }
        let lastObsDay = lastObservedEpochMs > 0
            ? Self.localDay(Date(timeIntervalSince1970: Double(lastObservedEpochMs) / 1000.0))
            : day
        let baseDay = (lastObsDay > day && lastObsDay <= today) ? lastObsDay : day
        let gap = Int((today.timeIntervalSince(baseDay) / 86_400).rounded())
        if gap > 0 { missedDays = min(missedDays + gap, 3650) }
        lastObservedEpochMs = max(lastObservedEpochMs, nowMs)
    }

    func missedSessionsSuggestion() -> Int? {
        guard missedSessions >= 3 else { return nil }
        return Self.goalLadder.last { $0 < goal }
    }

    mutating func applyConsentedGoalChange(_ requestedGoal: Int, userConsented: Bool) -> Bool {
        guard userConsented, Self.goalLadder.contains(requestedGoal) else { return false }
        goal = requestedGoal
        missedSessions = 0
        previous = []
        return true
    }

    func isGrantActive(nowEpochMs: Int64) -> Bool {
        let effectiveNow = max(nowEpochMs, lastObservedEpochMs)
        let untilMs = Int64((until.timeIntervalSince1970 * 1000.0).rounded(.down))
        return untilMs > 0 && effectiveNow < untilMs
    }

    func isEffectiveAdFree(nowEpochMs: Int64, isChild: Bool, hasPaidAdFree: Bool) -> Bool {
        isChild || hasPaidAdFree || isGrantActive(nowEpochMs: nowEpochMs)
    }

    func suggestion(now: Date, target: Int) -> Int? {
        guard valid, day == Self.localDay(now),
              goal == target, previous.count == 2 else { return nil }
        let days = previous + [Counts(completed: items.count, independent: independent)]
        let count = days.reduce(0) { $0 + $1.completed }
        let correct = days.reduce(0) { $0 + $1.independent }
        if days.allSatisfy({ $0.completed >= goal }) && correct * 100 >= count * 80 {
            return Self.goalLadder.first { $0 > goal }
        }
        if days.allSatisfy({ $0.completed < goal }) || correct * 100 < count * 65 {
            return Self.goalLadder.last { $0 < goal }
        }
        return nil
    }
}
