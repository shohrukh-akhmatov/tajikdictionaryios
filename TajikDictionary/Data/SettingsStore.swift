import Foundation
import CoreFoundation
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
    private let deletionOwnerPermit = AccountDeletionPermit()

    func deletionOwnerWitness() -> AccountDeletionPermit.Witness? { deletionOwnerPermit.capture() }

    func ownsDeletionOwner(_ witness: AccountDeletionPermit.Witness) -> Bool { deletionOwnerPermit.owns(witness) }
    // Legacy admission belongs to the original marker-absent launch, never
    // a later explicit marker that disappeared. Explicit writes retire it.
    private var onboardingLegacyDiscoveryAllowed: Bool
    private var onboardingInitialLegacyKeys: [String]
    private let legacyWidgetDefaults: UserDefaults?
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
        static let syncCode = "sync_code_v2"
        static let sprinterExamTag = "sprinter_exam_tag_v2"
        static let sprinterTargetEpochDay = "sprinter_target_epoch_day_v2"
        static let analyticsOptIn = "analytics_opt_in_v2"
        static let trialStartEpoch = "trial_start_epoch_v2"
        static let ifThenPlan = "if_then_plan_v2"
        static let recurringMistakes = "recurring_mistakes_v2"
        static let duelSessionSecret = "duel_session_secret_v1"
        static let lastSyncedBuddySig = "last_synced_buddy_sig_v1"
        static let duelLeagueOptOut = "duel_league_opt_out_v1"
        static func championshipEnrolledWeek(for profileId: String) -> String { "championship_enrolled_week_\(profileId)" }
        static func deletedFavoriteIds(for profileId: String) -> String { "deleted_fav_ids_\(profileId)" }
    }

    // MARK: - ZABONOMUZ v2 Settings & Zero-Willpower State

    /// Read only for exact registered deletion binding; no UUID or setting is created.
    var existingInstallIDForDeletion: String? {
        guard let existing = defaults.string(forKey: Keys.installId), !existing.isEmpty else { return nil }
        return existing
    }

    var installId: String {
        if let existing = defaults.string(forKey: Keys.installId), !existing.isEmpty {
            return existing
        }
        deletionOwnerPermit.retire()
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

    private(set) var reminderPreferenceRevision = UUID()
    private(set) var reminderPermissionGate = AmbientReminderPermissionGate<AmbientReminderPermissionScope>()
    private(set) var reminderPermissionUnconfirmed = false
    private var reminderLocalOptOut = false

    var reminderPreferences: AmbientReminderPreferences {
        .init(revision: reminderPreferenceRevision, enabled: notificationsEnabled,
              anchor: routineAnchor, cadence: notificationCadence, lockScreenPrivate: lockScreenPrivate)
    }

    private func advanceReminderPreferenceRevision() {
        reminderPreferenceRevision = UUID()
        reminderPermissionGate.retire()
    }

    var routineAnchor: RoutineAnchor {
        get { RoutineAnchor(rawValue: defaults.string(forKey: Keys.routineAnchor) ?? "") ?? .evening }
        set {
            let changed = newValue != routineAnchor
            defaults.set(newValue.rawValue, forKey: Keys.routineAnchor)
            if changed { advanceReminderPreferenceRevision() }
        }
    }

    var notificationsEnabled: Bool {
        !reminderLocalOptOut && (defaults.object(forKey: Keys.notificationsEnabled) as? Bool == true)
    }

    /// Intro prompting does not replace an explicit (including malformed)
    /// persisted local choice, or a locally blocked opt-out.
    var mayOfferIntroReminderPermission: Bool {
        defaults.object(forKey: Keys.notificationsEnabled) == nil &&
            !reminderLocalOptOut && !notificationsEnabled && !reminderPermissionUnconfirmed
    }

    private func persistReminderPreference(_ enabled: Bool) -> Bool {
        // OFF remains locally blocked even if persistence cannot be read back.
        if !enabled { reminderLocalOptOut = true }
        defaults.set(enabled, forKey: Keys.notificationsEnabled)
        let confirmed = defaults.object(forKey: Keys.notificationsEnabled) as? Bool == enabled
        if enabled { reminderLocalOptOut = !confirmed }
        return confirmed
    }

    var notificationCadence: NotificationCadence {
        get { NotificationCadence(rawValue: defaults.string(forKey: Keys.notificationCadence) ?? "") ?? .daily }
        set {
            let changed = newValue != notificationCadence
            defaults.set(newValue.rawValue, forKey: Keys.notificationCadence)
            if changed { advanceReminderPreferenceRevision() }
        }
    }

    typealias ReminderPermissionRequest = AmbientReminderPermissionGate<AmbientReminderPermissionScope>.Request

    func beginReminderPermission(rendered: AmbientReminderPermissionScope?,
                                 current: AmbientReminderPermissionScope?,
                                 foreground: Bool) -> ReminderPermissionRequest? {
        guard !notificationsEnabled, current?.preferenceRevision == reminderPreferenceRevision else { return nil }
        let request = reminderPermissionGate.begin(rendered: rendered, current: current, foreground: foreground)
        if request != nil { reminderPermissionUnconfirmed = false }
        return request
    }

    func permitsReminderPermission(_ request: ReminderPermissionRequest,
                                   current: AmbientReminderPermissionScope?, foreground: Bool) -> Bool {
        !notificationsEnabled && request.scope.preferenceRevision == reminderPreferenceRevision &&
            reminderPermissionGate.permits(request, current: current, foreground: foreground)
    }

    /// A retired request remains outstanding until its own OS result drains.
    func retireReminderPermission(showRetry: Bool = false) {
        if showRetry, reminderPermissionGate.authorizedRequest != nil { reminderPermissionUnconfirmed = true }
        reminderPermissionGate.retire()
    }

    func finishReminderPermission(_ request: ReminderPermissionRequest,
                                  current: AmbientReminderPermissionScope?,
                                  foreground: Bool, granted: Bool) {
        let currentRequest = permitsReminderPermission(request, current: current, foreground: foreground)
        let accepted = reminderPermissionGate.finish(request, current: current, foreground: foreground,
                                                     granted: currentRequest && granted)
        guard currentRequest else { return }
        if accepted {
            // A failed local preference readback is not an enabled state.
            reminderPermissionUnconfirmed = !persistReminderPreference(true)
            advanceReminderPreferenceRevision()
        } else {
            reminderPermissionUnconfirmed = true
        }
    }

    func disableReminderExplicitly() {
        reminderPermissionUnconfirmed = !persistReminderPreference(false)
        advanceReminderPreferenceRevision()
    }

    func disableReminderForUnavailablePermission(expected: AmbientReminderPreferences) {
        guard reminderPreferences == expected, notificationsEnabled else { return }
        _ = persistReminderPreference(false)
        reminderPermissionUnconfirmed = true
        advanceReminderPreferenceRevision()
    }

    var ignoredNotificationCount: Int {
        get { defaults.integer(forKey: Keys.ignoredNotifCount) }
        set { defaults.set(max(0, newValue), forKey: Keys.ignoredNotifCount) }
    }

    var lockScreenPrivate: Bool {
        get { defaults.object(forKey: Keys.lockScreenPrivate) as? Bool ?? true }
        set {
            let changed = newValue != lockScreenPrivate
            defaults.set(newValue, forKey: Keys.lockScreenPrivate)
            if changed { advanceReminderPreferenceRevision() }
        }
    }

    var autoLearnAllLookups: Bool {
        get { defaults.bool(forKey: Keys.autoLearnAllLookups) }
        set { defaults.set(newValue, forKey: Keys.autoLearnAllLookups) }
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

    enum SprinterExam: String, Codable, Hashable {
        case ielts, toefl
        case torflPatent = "torfl_patent"

        var label: String {
            switch self {
            case .ielts: return AppLanguage.localized("IELTS Academic")
            case .toefl: return AppLanguage.localized("TOEFL Core")
            case .torflPatent: return AppLanguage.localized("TORFL / work permit")
            }
        }
    }

    struct SprinterPlan: Equatable, Codable {
        let exam: SprinterExam
        let targetEpochDay: Int

        // Gregorian year 9999 upper bound; valid plans derive from local civil day.
        private static let latestEpochDay = 2_932_896
        var isValid: Bool { (1...Self.latestEpochDay).contains(targetEpochDay) }

        static func make(mode: DictionaryMode, duration: Int, today: Int) -> Self? {
            guard duration == 14 || duration == 30 else { return nil }
            let exam: SprinterExam
            switch mode.partner {
            case .english: exam = .ielts
            case .russian: exam = .torflPatent
            default: return nil
            }
            let (target, overflow) = today.addingReportingOverflow(duration)
            guard !overflow, today >= 0 else { return nil }
            let plan = Self(exam: exam, targetEpochDay: target)
            return plan.isValid ? plan : nil
        }

        func daysLeft(today: Int) -> Int? {
            guard isValid else { return nil }
            if today >= targetEpochDay { return 0 }
            let (days, overflow) = targetEpochDay.subtractingReportingOverflow(today)
            return overflow ? nil : days
        }
    }

    struct SprinterPlanRecord: Codable {
        let profileID: String
        let createdAtMs: Int64
        let revision: UUID
        let plan: SprinterPlan?
    }

    struct SprinterPlanPreimage: Equatable {
        let raw: Data?
        let plan: SprinterPlan?

        static func capture(rawObject: Any?, profileID: String, createdAtMs: Int64) -> Self? {
            guard let rawObject else { return .init(raw: nil, plan: nil) }
            guard let raw = rawObject as? Data, raw.count <= 4096,
                  let record = try? JSONDecoder().decode(SprinterPlanRecord.self, from: raw),
                  record.profileID.utf8.elementsEqual(profileID.utf8),
                  record.createdAtMs == createdAtMs,
                  record.plan?.isValid != false else { return nil }
            return .init(raw: raw, plan: record.plan)
        }
    }

    private(set) var sprinterPlanRevision = UUID()

    struct SprinterPlanFrame: Equatable {
        let origin: WordGameLaunchOrigin
        let accessActivation: UUID
        let planRevision: UUID
        let preimage: SprinterPlanPreimage
    }

    enum SprinterPlanWriteOutcome: Equatable {
        case confirmed, unavailable, unconfirmed
    }

    // Device-global v2 fields lack learner provenance. Preserve those bytes,
    // never adopt or rewrite them as the active learner's plan.
    static func sprinterStorageKey(profileID: String, createdAtMs: Int64) -> String {
        "sprinter_plan_v3_\(profileID.utf8.count)_\(profileID)_\(createdAtMs)"
    }

    func captureSprinterPlan(origin: WordGameLaunchOrigin, context: ModelContext,
                             mountedOrigin: SavedWordProfileOrigin?) -> SprinterPlanFrame? {
        guard plusActive, origin.isCurrent(settings: self, context: context, origin: mountedOrigin),
              admitsMountedProfileAuthority(origin.owner) else { return nil }
        let owner = origin.owner
        let key = Self.sprinterStorageKey(profileID: owner.profileID, createdAtMs: owner.createdAtMs)
        guard let preimage = SprinterPlanPreimage.capture(rawObject: defaults.object(forKey: key),
                profileID: owner.profileID, createdAtMs: owner.createdAtMs) else { return nil }
        return .init(origin: origin, accessActivation: writingAccessActivation,
                     planRevision: sprinterPlanRevision, preimage: preimage)
    }

    func writeSprinterPlan(expected: SprinterPlanFrame, context: ModelContext,
                           mountedOrigin: SavedWordProfileOrigin?, duration: Int?,
                           now: Date = .now) -> SprinterPlanWriteOutcome {
        guard captureSprinterPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin) == expected
        else { return .unavailable }
        let plan: SprinterPlan?
        if let duration {
            guard expected.preimage.plan == nil,
                  let admitted = SprinterPlan.make(mode: expected.origin.mode, duration: duration,
                                                   today: Self.todayEpochDay(now: now)) else { return .unavailable }
            plan = admitted
        } else {
            guard expected.preimage.plan != nil else { return .unavailable }
            plan = nil
        }
        let owner = expected.origin.owner
        let key = Self.sprinterStorageKey(profileID: owner.profileID, createdAtMs: owner.createdAtMs)
        // Clear writes an explicit empty generation, rather than reclaiming an
        // old absent preimage. This rejects create-clear-create ABA callbacks.
        let record = SprinterPlanRecord(profileID: owner.profileID, createdAtMs: owner.createdAtMs,
                                        revision: UUID(), plan: plan)
        guard let encoded = try? JSONEncoder().encode(record), encoded.count <= 4096,
              captureSprinterPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin) == expected
        else { return .unavailable }
        defaults.set(encoded, forKey: key)
        sprinterPlanRevision = UUID()
        guard let observed = captureSprinterPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin),
              observed.accessActivation == expected.accessActivation,
              observed.preimage.raw == encoded, observed.preimage.plan == plan else { return .unconfirmed }
        return .confirmed
    }

    /// Epoch seconds when the free trial started (0 when none).
    var trialStartEpoch: TimeInterval {
        get { defaults.double(forKey: Keys.trialStartEpoch) }
        set { defaults.set(newValue, forKey: Keys.trialStartEpoch) }
    }

    struct IfThenPlanRecord: Codable {
        let profileID: String
        let createdAtMs: Int64
        let revision: UUID
        let text: String
    }

    struct IfThenPlanPreimage: Equatable {
        let raw: Data?
        let text: String

        var displayText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

        static func admits(_ text: String) -> Bool {
            // Keep the prior 120-character policy; the byte guard also bounds
            // pathological single graphemes before counting user-visible characters.
            text.utf8.prefix(4097).count <= 4096 && text.count <= 120
        }

        static func capture(rawObject: Any?, profileID: String, createdAtMs: Int64) -> Self? {
            guard let rawObject else { return .init(raw: nil, text: "") }
            guard let raw = rawObject as? Data, raw.count <= 32_768,
                  let record = try? JSONDecoder().decode(IfThenPlanRecord.self, from: raw),
                  record.profileID.utf8.elementsEqual(profileID.utf8), record.createdAtMs == createdAtMs,
                  admits(record.text) else { return nil }
            return .init(raw: raw, text: record.text)
        }
    }

    private(set) var ifThenPlanRevision = UUID()

    struct IfThenPlanFrame: Equatable {
        let origin: WordGameLaunchOrigin
        let revision: UUID
        let preimage: IfThenPlanPreimage
    }

    enum IfThenPlanWriteOutcome: Equatable { case confirmed, unavailable, unconfirmed }

    // The old device-global v2 text lacks learner identity. Preserve it untouched;
    // it must never be adopted, displayed or overwritten on a new learner's behalf.
    static func ifThenStorageKey(profileID: String, createdAtMs: Int64) -> String {
        "if_then_plan_v3_\(profileID.utf8.count)_\(profileID)_\(createdAtMs)"
    }

    func captureIfThenPlan(origin: WordGameLaunchOrigin, context: ModelContext,
                           mountedOrigin: SavedWordProfileOrigin?) -> IfThenPlanFrame? {
        guard origin.isCurrent(settings: self, context: context, origin: mountedOrigin),
              admitsMountedProfileAuthority(origin.owner) else { return nil }
        let owner = origin.owner
        let key = Self.ifThenStorageKey(profileID: owner.profileID, createdAtMs: owner.createdAtMs)
        guard let preimage = IfThenPlanPreimage.capture(rawObject: defaults.object(forKey: key),
                profileID: owner.profileID, createdAtMs: owner.createdAtMs) else { return nil }
        return .init(origin: origin, revision: ifThenPlanRevision, preimage: preimage)
    }

    func writeIfThenPlan(_ text: String, expected: IfThenPlanFrame, context: ModelContext,
                         mountedOrigin: SavedWordProfileOrigin?) -> IfThenPlanWriteOutcome {
        guard IfThenPlanPreimage.admits(text),
              captureIfThenPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin) == expected
        else { return .unavailable }
        if text.utf8.elementsEqual(expected.preimage.text.utf8) { return .confirmed }
        let owner = expected.origin.owner
        let key = Self.ifThenStorageKey(profileID: owner.profileID, createdAtMs: owner.createdAtMs)
        // Empty text is a new scoped cleared generation, never removal of
        // ambiguous legacy text or restoration of a previously absent preimage.
        let record = IfThenPlanRecord(profileID: owner.profileID, createdAtMs: owner.createdAtMs,
                                      revision: UUID(), text: text)
        guard let encoded = try? JSONEncoder().encode(record), encoded.count <= 32_768,
              captureIfThenPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin) == expected
        else { return .unavailable }
        defaults.set(encoded, forKey: key)
        ifThenPlanRevision = UUID()
        guard let observed = captureIfThenPlan(origin: expected.origin, context: context, mountedOrigin: mountedOrigin),
              observed.preimage.raw == encoded,
              observed.preimage.text.utf8.elementsEqual(text.utf8) else { return .unconfirmed }
        return .confirmed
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
    // A plan change (including an away-and-back transition) retires old writing visits.
    private(set) var writingAccessActivation = UUID()
    var studyPlan: StudyPlan = .free {
        didSet {
            if oldValue != studyPlan {
                profileEditorRevision = UUID()
                writingAccessActivation = UUID()
            }
        }
    }
    var plusActive: Bool { studyPlan >= .plus }
    var adsRemoved = false
    // Preserve malformed legacy values and unknown keys rather than replacing
    // the whole map with an empty one. A malformed individual feature does not
    // grant a new allowance or block a different valid feature.
    private var dailyUsage: [String: Any] = [:] {
        didSet { defaults.set(dailyUsage, forKey: "study_daily_usage_v1") }
    }
    private var dailyUsageStorageAvailable = true

    private static let quotaFeatures: [StudyAllowance] = [.sentences, .translations, .writingFeedback]

    private static func quotaInteger(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType))
        else { return nil }
        return Int(number.stringValue)
    }

    private func allowanceFrame(_ feature: StudyAllowance, now: Date) -> (day: Int, storedDay: Int?, used: Int)? {
        guard dailyUsageStorageAvailable, now.timeIntervalSince1970.isFinite else { return nil }
        let seconds = Calendar.current.startOfDay(for: now).timeIntervalSince1970
        guard let day = Int(exactly: seconds) else { return nil }
        let storedDay: Int?
        if dailyUsage.isEmpty {
            storedDay = nil
        } else {
            guard let recorded = Self.quotaInteger(dailyUsage["day"]), recorded <= day else { return nil }
            storedDay = recorded
        }
        let storedUsed: Int
        if let raw = dailyUsage[feature.rawValue] {
            guard let parsed = Self.quotaInteger(raw), parsed >= 0 else { return nil }
            storedUsed = parsed
        } else {
            storedUsed = 0
        }
        return (day, storedDay, storedDay == day ? storedUsed : 0)
    }

    /// A held or malformed allowance is not evidence that the learner used all checks.
    func allowanceStorageUnavailable(_ feature: StudyAllowance, now: Date = .now) -> Bool {
        feature.limit(for: studyPlan) != nil && allowanceFrame(feature, now: now) == nil
    }

    // One allowance per installation, shared across profiles and entry points.
    func remaining(_ feature: StudyAllowance, now: Date = .now) -> Int? {
        guard let limit = feature.limit(for: studyPlan) else { return nil }
        guard let frame = allowanceFrame(feature, now: now), frame.used < limit else { return 0 }
        return limit - frame.used
    }

    func consume(_ feature: StudyAllowance, count: Int = 1, now: Date = .now) -> Bool {
        guard count > 0 else { return false }
        guard let limit = feature.limit(for: studyPlan) else { return true }
        guard let frame = allowanceFrame(feature, now: now),
              frame.used < limit, count <= limit - frame.used else { return false }
        var next = dailyUsage
        if frame.storedDay != frame.day {
            // The usual new-day reset applies to valid known counters, never
            // to malformed counters or unknown fields.
            for item in Self.quotaFeatures {
                if let old = Self.quotaInteger(next[item.rawValue]), old >= 0 {
                    next.removeValue(forKey: item.rawValue)
                }
            }
        }
        let updated = frame.used + count
        next["day"] = frame.day
        next[feature.rawValue] = updated
        dailyUsage = next
        guard let persisted = defaults.dictionary(forKey: "study_daily_usage_v1"),
              Self.quotaInteger(persisted["day"]) == frame.day,
              Self.quotaInteger(persisted[feature.rawValue]) == updated else {
            dailyUsageStorageAvailable = false
            return false
        }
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
        guard let key = milestoneKey, let data = defaults.object(forKey: key) as? Data
        else { return nil }
        return PracticeMilestones.decodeStrict(data, ownerID: activeProfileId)
    }

    private var pendingMilestoneKey: String? {
        milestoneKey.map { "pending_\($0)" }
    }

    private func matchesMilestoneBytes(_ expected: Data?, key: String) -> Bool {
        if let expected { return (defaults.object(forKey: key) as? Data) == expected }
        return defaults.object(forKey: key) == nil
    }

    // Called only after the existing mounted grade acknowledgement. Local
    // journal confirmation is not a grade, grant, or disk-atomic two-key receipt.
    @discardableResult
    func recordCompletedItem(id: Int64, unaided: Bool, at now: Date, current: () -> Bool) -> PracticeJournalWrite {
        guard current(), milestoneKey != nil,
              let nowMs = PracticeMilestones.epochMilliseconds(now) else { return .held }
        let dayKey = PracticeMilestones.localDayKey(now)
        let receipt = QualifiedPracticeReceipt(
            receiptID: "wg_\(dayKey)_\(id)_\(unaided ? 1 : 0)",
            activityKind: .wordGame,
            ownerID: activeProfileId,
            itemID: id,
            unaided: unaided,
            completedAtEpochMs: nowMs,
            localDayKey: dayKey,
            isoWeekKey: PracticeMilestones.isoWeekKey(now),
            verifiedDurable: true
        )
        return recordQualifiedPracticeReceipt(receipt, at: now, current: current)
    }

    /// Persist the exact pending receipt before attempting projection. A
    /// malformed existing value is never an empty queue or migration advice.
    @discardableResult
    func recordQualifiedPracticeReceipt(_ receipt: QualifiedPracticeReceipt, at now: Date = Date(),
                                        current: () -> Bool) -> PracticeJournalWrite {
        guard current(), let key = milestoneKey, let pendingKey = pendingMilestoneKey else { return .held }
        let owner = activeProfileId
        let activation = savedWordActivation
        func admits() -> Bool {
            current() && activeProfileId.utf8.elementsEqual(owner.utf8) &&
                savedWordActivation == activation && milestoneKey == key && pendingMilestoneKey == pendingKey
        }
        guard receipt.isValid(for: owner) else { return .invalid }

        let rawObject = defaults.object(forKey: pendingKey)
        let raw = rawObject as? Data
        let journal: PendingPracticeReceiptJournal
        if rawObject == nil { journal = .init(pending: []) }
        else if let raw, let decoded = PendingPracticeReceiptJournal.decode(raw, ownerID: owner) { journal = decoded }
        else { return .malformed }

        // If legacy embedded rows are readable, include them in capacity and
        // full-payload conflict checks without dropping or overwriting them.
        // An unreadable milestone remains untouched; its separately admitted
        // receipt can still be kept pending for recovery.
        var admissionJournal = journal
        if let old = defaults.object(forKey: key) as? Data,
           let milestone = PracticeMilestones.decodeStrict(old, ownerID: owner) {
            guard let merged = journal.merged(with: milestone.pendingReceipts, ownerID: owner) else { return .held }
            admissionJournal = merged
        }
        let admission = admissionJournal.admit(receipt, ownerID: owner)
        switch admission.disposition {
        case .full: return .full
        case .conflict: return .conflict
        case .invalid: return .invalid
        case .exactAlreadyPending: break
        case .added:
            // Write only the separate queue, not a destructive migration of
            // the legacy embedded receipt representation.
            let separate = journal.admit(receipt, ownerID: owner)
            guard separate.disposition == .added,
                  let pendingData = separate.journal.encoded(ownerID: owner),
                  admits(), matchesMilestoneBytes(raw, key: pendingKey) else { return .unconfirmed }
            defaults.set(pendingData, forKey: pendingKey)
            guard admits(), matchesMilestoneBytes(pendingData, key: pendingKey) else { return .unconfirmed }
        }
        guard admits() else { return .unconfirmed }
        return replayPendingPracticeReceipts(at: now, current: admits)
    }

    /// Projects only newly positive exact receipts. Read back the projection
    /// before removing those rows from the still-exact separate journal.
    /// UserDefaults cannot establish an atomic two-key crash-safe transaction.
    @discardableResult
    func replayPendingPracticeReceipts(at now: Date = Date(), current: () -> Bool) -> PracticeJournalWrite {
        guard current(), let key = milestoneKey, let pendingKey = pendingMilestoneKey,
              PracticeMilestones.epochMilliseconds(now) != nil else { return .held }
        let owner = activeProfileId
        let activation = savedWordActivation
        func admits() -> Bool {
            current() && activeProfileId.utf8.elementsEqual(owner.utf8) &&
                savedWordActivation == activation && milestoneKey == key && pendingMilestoneKey == pendingKey
        }

        let rawObject = defaults.object(forKey: pendingKey)
        let raw = rawObject as? Data
        let journal: PendingPracticeReceiptJournal
        if rawObject == nil { journal = .init(pending: []) }
        else if let raw, let decoded = PendingPracticeReceiptJournal.decode(raw, ownerID: owner) { journal = decoded }
        else { return .malformed }

        let originalObject = defaults.object(forKey: key)
        let original = originalObject as? Data
        var record: PracticeMilestones
        if originalObject == nil { record = .init(day: PracticeMilestones.localDay(now), goal: dailyGoal) }
        else if let original, let decoded = PracticeMilestones.decodeStrict(original, ownerID: owner) { record = decoded }
        else { return .malformed }

        let legacy = record.pendingReceipts
        guard let merged = journal.merged(with: legacy, ownerID: owner) else { return .held }
        var applied = Set<String>()
        for receipt in merged.pending {
            if record.applyQualifiedReceipt(receipt, expectedOwnerID: owner, target: dailyGoal, observedAt: now) {
                applied.insert(receipt.receiptID)
            }
        }
        // Historic ID-only markers, wrong day, rollback, future time, capped
        // or ambiguous items are held verbatim. An unchanged projection is
        // never permission to consume an exact receipt.
        guard !applied.isEmpty else { return merged.pending.isEmpty ? .confirmedLocal : .held }

        record.pendingReceipts = legacy.filter { !applied.contains($0.receiptID) }
        let remaining = journal.pending.filter { !applied.contains($0.receiptID) }
        let remainingData: Data?
        if remaining == journal.pending { remainingData = raw }
        else if remaining.isEmpty { remainingData = nil }
        else {
            guard let encoded = PendingPracticeReceiptJournal(pending: remaining).encoded(ownerID: owner)
            else { return .unconfirmed }
            remainingData = encoded
        }
        guard record.valid, let data = try? JSONEncoder().encode(record),
              PracticeMilestones.decodeStrict(data, ownerID: owner) == record,
              admits(), matchesMilestoneBytes(original, key: key), matchesMilestoneBytes(raw, key: pendingKey)
        else { return .unconfirmed }

        defaults.set(data, forKey: key)
        guard admits(), matchesMilestoneBytes(data, key: key), matchesMilestoneBytes(raw, key: pendingKey)
        else { return .unconfirmed }
        if remainingData != raw {
            // Exact committed projection is visible before removing only its
            // positively applied rows. A crash between keys retains ambiguous
            // receipts; an old ID-only marker cannot prove full-payload application.
            if let remainingData { defaults.set(remainingData, forKey: pendingKey) }
            else { defaults.removeObject(forKey: pendingKey) }
        }
        guard admits(), matchesMilestoneBytes(data, key: key), matchesMilestoneBytes(remainingData, key: pendingKey)
        else { return .unconfirmed }
        milestoneRevision = UUID()
        return .confirmedLocal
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

    // The extension cannot prove its current mounted learner. It intentionally
    // shows neutral Practice, so never persist another learner's counts to it.
    @available(*, deprecated, message: "The widget is neutral; do not publish learner progress.")
    func syncWidgetWeeklyProgress(completedDays _: Int, goalDays _: Int) {}

    static func clearLegacyWidgetWeeklyProgress(appDefaults: UserDefaults, widgetDefaults: UserDefaults?) {
        // Prior builds fell back to app defaults if the group was unavailable.
        // Clear only those two keys in both locations, never unrelated settings.
        for key in ["widget_weekly_completed", "widget_weekly_goal"] {
            appDefaults.removeObject(forKey: key)
            widgetDefaults?.removeObject(forKey: key)
        }
    }

    private func clearLegacyWidgetWeeklyProgress() {
        Self.clearLegacyWidgetWeeklyProgress(appDefaults: defaults, widgetDefaults: legacyWidgetDefaults)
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

    var lastSyncedBuddySignature: String {
        get { defaults.string(forKey: Keys.lastSyncedBuddySig) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastSyncedBuddySig) }
    }

    var duelLeagueOptOut: Bool {
        get { defaults.bool(forKey: Keys.duelLeagueOptOut) }
        set { defaults.set(newValue, forKey: Keys.duelLeagueOptOut) }
    }

    var championshipEnrolledWeek: String {
        get { defaults.string(forKey: Keys.championshipEnrolledWeek(for: activeProfileId)) ?? "" }
        set { defaults.set(newValue, forKey: Keys.championshipEnrolledWeek(for: activeProfileId)) }
    }

    static func currentUtcIsoWeekKey(date: Date = Date()) -> String {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let year = calendar.component(.yearForWeekOfYear, from: date)
        let week = calendar.component(.weekOfYear, from: date)
        return String(format: "%04d-W%02d", year, week)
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

    private var profileEditorRevision = UUID()

    var profiles: [LearnerProfile] {
        willSet { deletionOwnerPermit.retire() }
        didSet {
            // Every registry mutation retires a mounted profile editor, even an
            // inactive learner's role ABA or an identical restore.
            profileEditorRevision = UUID()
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

    private(set) var savedWordActivation = UUID() {
        willSet { deletionOwnerPermit.retire() }
    }

    var activeProfileId: String {
        willSet { if !newValue.utf8.elementsEqual(activeProfileId.utf8) { deletionOwnerPermit.retire() } }
        didSet {
            if !activeProfileId.utf8.elementsEqual(oldValue.utf8) { invalidateSavedWordRoutes() }
            defaults.set(activeProfileId, forKey: Keys.activeProfileId)
        }
    }

    /// Invalidate old row callbacks and open saved snapshots, including when restore keeps the same profile.
    func invalidateSavedWordRoutes() {
        savedWordActivation = UUID()
        retireReminderPermission()
        reminderPermissionUnconfirmed = false
        // Includes owner changes, same-ID role/incarnation edits and restores.
        clearLegacyWidgetWeeklyProgress()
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
        didSet {
            onboardingLegacyDiscoveryAllowed = false
            onboardingInitialLegacyKeys.removeAll()
            defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding)
        }
    }

    enum OnboardingPersistenceMarker: Equatable {
        case absent, pending, completed, unconfirmed
    }

    /// Explicit false is different from absence: an interrupted new setup
    /// must not be mistaken for a legacy user after other settings appear.
    var onboardingPersistenceMarker: OnboardingPersistenceMarker {
        Self.decodeOnboardingMarker(defaults.object(forKey: Keys.hasCompletedOnboarding))
    }

    private static func decodeOnboardingMarker(_ raw: Any?) -> OnboardingPersistenceMarker {
        guard let raw else { return .absent }
        // UserDefaults returns bridged values; an arbitrary string or number
        // is not an explicit true/false boolean and must not trigger fallback.
        guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID(),
              let value = raw as? Bool else { return .unconfirmed }
        return value ? .completed : .pending
    }

    var onboardingReleaseReady: Bool {
        guard hasCompletedOnboarding else { return false }
        switch onboardingPersistenceMarker {
        case .completed: return true
        case .absent:
            return allowsLegacyOnboardingDiscovery &&
                onboardingInitialLegacyKeys.contains { defaults.object(forKey: $0) != nil }
        case .pending, .unconfirmed: return false
        }
    }

    var allowsLegacyOnboardingDiscovery: Bool {
        onboardingLegacyDiscoveryAllowed && onboardingPersistenceMarker == .absent
    }

    var onboardingRecoveryRequired: Bool {
        let marker = onboardingPersistenceMarker
        return marker == .unconfirmed ||
            (marker == .absent && !onboardingLegacyDiscoveryAllowed) ||
            (hasCompletedOnboarding && !onboardingReleaseReady)
    }

    /// Read only from this SettingsStore's actual defaults, never .standard
    /// behind an injected store. This is synchronous acknowledgement, not a
    /// crash-durable or atomic multi-key transaction.
    func onboardingSetupPersisted(profileID: String, mode: DictionaryMode? = nil,
                                  studyMode: DictionaryMode? = nil,
                                  language: AppLanguage? = nil,
                                  anchor: RoutineAnchor? = nil) -> Bool {
        guard activeProfileId == profileID else { return false }
        if let mode, defaults.string(forKey: Keys.mode) != mode.rawValue { return false }
        if let studyMode {
            guard defaults.string(forKey: Keys.studyMode(for: profileID)) == studyMode.rawValue else { return false }
            if profileID == LearnerProfile.defaultProfileId,
               defaults.string(forKey: Keys.studyMode) != studyMode.rawValue { return false }
        }
        if let language, defaults.string(forKey: Keys.appLanguage) != language.rawValue { return false }
        if let anchor, defaults.string(forKey: Keys.routineAnchor) != anchor.rawValue { return false }
        return true
    }

    /// Process-local receipt fence for explicit dictionary-mode actions, including ABA.
    private(set) var dictionaryModeActivation = UUID()

    var mode: DictionaryMode {
        willSet { if newValue != mode { deletionOwnerPermit.retire() } }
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
        willSet { if newValue != studyMode { deletionOwnerPermit.retire() } }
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
    private(set) var practiceSessionID = UUID() {
        willSet { deletionOwnerPermit.retire() }
    }
    // In-memory invalidation only; never persisted or used as a learner identity.
    private(set) var grammarEvidenceRevision = UUID()

    func invalidateGrammarEvidence() { grammarEvidenceRevision = UUID() }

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

    /// Continue only a confirmed Quick report on its still-current attempt.
    /// No duplicate activation or stale report can replace an existing draft.
    @MainActor
    func savePracticeContinuation(from quick: DiagnosticPlacementEngine.AdaptiveStepper,
                                  expectedReport: DiagnosticReport, owningContext: ModelContext,
                                  mountedOrigin: SavedWordProfileOrigin?, origin: PracticeCheckOrigin,
                                  attempt: UUID) -> DiagnosticPlacementEngine.AdaptiveStepper? {
        guard ownsPracticeCheck(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt),
              let saved = currentPracticeCheckState(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin),
              saved.draft == nil, saved.report == expectedReport,
              let continued = quick.continuation(matching: expectedReport),
              DiagnosticPlacementInputBudget.admits(continued.draft),
              savePractice(PracticeState(draft: continued.draft, report: expectedReport),
                           owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt),
              ownsPracticeCheck(owningContext: owningContext, mountedOrigin: mountedOrigin, origin: origin, attempt: attempt)
        else { return nil }
        return continued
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

    init(defaults: UserDefaults = .standard, preOpenInventory: PreOpenStorageInventory? = nil,
         legacyWidgetDefaults: UserDefaults? = nil) {
        self.defaults = defaults
        let initialOnboardingMarker = Self.decodeOnboardingMarker(defaults.object(forKey: Keys.hasCompletedOnboarding))
        let initialLegacyKeys = initialOnboardingMarker == .absent
            ? Keys.legacyUsageMarkers.filter { defaults.object(forKey: $0) != nil } : []
        self.onboardingLegacyDiscoveryAllowed = initialOnboardingMarker == .absent
        self.onboardingInitialLegacyKeys = initialLegacyKeys
        // Custom/fake stores never fall through to the real shared group.
        self.legacyWidgetDefaults = legacyWidgetDefaults
            ?? (defaults === UserDefaults.standard ? UserDefaults(suiteName: "group.com.shohlabs.langlearn") : nil)
        self.preOpenInventory = preOpenInventory ?? PreOpenLegacyInventory.scanDefault()
        if let rawUsage = defaults.object(forKey: "study_daily_usage_v1") {
            if let usage = rawUsage as? [String: Any] {
                self.dailyUsage = usage
            } else {
                self.dailyUsageStorageAvailable = false
            }
        }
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

        let savedMode = defaults.string(forKey: Keys.mode).flatMap(DictionaryMode.init(rawValue:)) ?? .tjEn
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
        switch initialOnboardingMarker {
        case .absent:
            self.hasCompletedOnboarding = !initialLegacyKeys.isEmpty
        case .completed:
            self.hasCompletedOnboarding = true
        case .pending, .unconfirmed:
            self.hasCompletedOnboarding = false
        }

        // A prior app process may have left ownerless values even before a switch.
        clearLegacyWidgetWeeklyProgress()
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


    enum ErrorEventWriteOutcome: Equatable {
        case confirmed, unavailable, unconfirmed
    }

    /// Only an exact mounted owner/visit may authorize this isolated write.
    /// Never save a dirty borrowed UI context or delete unrelated error history.
    @discardableResult
    func recordErrorEvent(
        context: SwiftData.ModelContext,
        category: String,
        source: String,
        itemId: String,
        sessionId: String,
        expectedText: String = "",
        actualText: String = "",
        now: Date = .now,
        authorize: () -> Bool,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) -> ErrorEventWriteOutcome {
        guard authorize(), !context.hasChanges,
              now.timeIntervalSinceReferenceDate.isFinite else { return .unavailable }
        let writer = ModelContext(context.container)
        writer.autosaveEnabled = false
        let rec = ErrorEventRecord(category: category, source: source, itemId: itemId,
            sessionId: sessionId, expectedText: expectedText, actualText: actualText, createdAt: now)
        let id = rec.id
        var query = FetchDescriptor<ErrorEventRecord>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 2
        let earSource = "pronunciation_lab"
        let earSession = "ear_trainer"
        let isEar = source.utf8.elementsEqual(earSource.utf8) &&
            sessionId.utf8.elementsEqual(earSession.utf8)
        let earScope = FetchDescriptor<ErrorEventRecord>(predicate: #Predicate {
            $0.source == earSource && $0.sessionId == earSession
        })
        var expectedEarCount: Int?
        var expectedOtherCount: Int?
        do {
            guard try writer.fetch(query).isEmpty, authorize(), !context.hasChanges else { return .unavailable }
            if isEar {
                let total = try writer.fetchCount(FetchDescriptor<ErrorEventRecord>())
                let earCount = try writer.fetchCount(earScope)
                guard total >= 0, (0...total).contains(earCount) else { return .unavailable }
                let otherCount = total - earCount
                // Keep the unrelated diagnostic history intact. Legacy stores with
                // 500+ unrelated events may exceed the overall budget by this one
                // newly recorded Ear Trainer event; never erase other diagnostics.
                let keepPrevious = max(0, 499 - otherCount)
                let excess = max(0, earCount - keepPrevious)
                if excess > 0 {
                    var oldestQuery = earScope
                    oldestQuery.sortBy = [SortDescriptor(\.createdAt), SortDescriptor(\.id)]
                    oldestQuery.fetchLimit = excess
                    let oldest = try writer.fetch(oldestQuery)
                    guard oldest.count == excess,
                          oldest.allSatisfy({
                              $0.source.utf8.elementsEqual(earSource.utf8) &&
                                  $0.sessionId.utf8.elementsEqual(earSession.utf8)
                          }), authorize(), !context.hasChanges else { return .unavailable }
                    for row in oldest { writer.delete(row) }
                }
                expectedEarCount = earCount - excess + 1
                expectedOtherCount = otherCount
            }
            // Stage the actual current error after pruning older owned rows, so
            // a backward clock or tied timestamp cannot erase this event.
            writer.insert(rec)
            guard authorize(), !context.hasChanges else {
                writer.rollback()
                return .unavailable
            }
        } catch {
            writer.rollback()
            return .unavailable
        }
        do {
            try save(writer)
            guard !writer.hasChanges else { writer.rollback(); return .unconfirmed }
        } catch {
            writer.rollback()
            return .unconfirmed
        }
        // A failed readback may have followed a real commit. No repeat write.
        guard authorize(), !context.hasChanges else { return .unconfirmed }
        let reader = ModelContext(context.container)
        reader.autosaveEnabled = false
        guard let rows = try? reader.fetch(query), rows.count == 1, let row = rows.first,
              row.id == id, row.category.utf8.elementsEqual(category.utf8),
              row.source.utf8.elementsEqual(source.utf8), row.itemId.utf8.elementsEqual(itemId.utf8),
              row.sessionId.utf8.elementsEqual(sessionId.utf8),
              row.expectedText.utf8.elementsEqual(expectedText.utf8),
              row.actualText.utf8.elementsEqual(actualText.utf8),
              abs(row.createdAt.timeIntervalSince(now)) < 0.001,
              authorize(), !context.hasChanges else { return .unconfirmed }
        if let expectedEarCount, let expectedOtherCount {
            guard let observedEarCount = try? reader.fetchCount(earScope),
                  let observedTotal = try? reader.fetchCount(FetchDescriptor<ErrorEventRecord>()),
                  observedEarCount == expectedEarCount,
                  observedTotal >= observedEarCount,
                  observedTotal - observedEarCount == expectedOtherCount,
                  authorize(), !context.hasChanges else { return .unconfirmed }
        }
        return .confirmed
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

    struct ProfileManagementFrame: Equatable {
        fileprivate let settingsID: ObjectIdentifier
        fileprivate let activation: UUID
        fileprivate let revision: UUID
        fileprivate let rawRegistry: Data?
        fileprivate let rawActive: String?
        fileprivate let profiles: [LearnerProfile]
        fileprivate let active: LearnerProfile
    }

    struct ProfileEditorReceipt: Equatable {
        fileprivate let frame: ProfileManagementFrame
        let target: LearnerProfile?
        let mayDelete: Bool
    }

    struct ProfileSwitchReceipt: Equatable {
        fileprivate let frame: ProfileManagementFrame
        fileprivate let target: LearnerProfile
        var needsParent: Bool { frame.active.isChild && frame.active.id != target.id }
    }

    private func profileManagementFrame() -> ProfileManagementFrame? {
        // Raw registry must agree with the live observations. Do not interpret
        // an unknown stored role as adult or a dangling ID as the default.
        let rawRegistryValue = defaults.object(forKey: Keys.profilesData)
        let rawActiveValue = defaults.object(forKey: Keys.activeProfileId)
        let rawRegistry = rawRegistryValue as? Data
        let rawActive = rawActiveValue as? String
        guard rawRegistryValue == nil || rawRegistry != nil,
              rawActiveValue == nil || rawActive != nil,
              !profiles.isEmpty, profiles.count <= LearnerProfile.maxProfiles,
              Set(profiles.map { $0.id.lowercased() }).count == profiles.count,
              let active = profiles.first(where: { $0.id.utf8.elementsEqual(activeProfileId.utf8) }),
              rawActive.map({ $0.utf8.elementsEqual(activeProfileId.utf8) }) ?? true
        else { return nil }
        if let rawRegistry {
            guard let rows = FavoritesBackupImportPreflight.strictStoreRegistryIdentities(rawRegistry),
                  rows.count == profiles.count,
                  (try? JSONDecoder().decode([LearnerProfile].self, from: rawRegistry)) == profiles
            else { return nil }
            for (raw, stored) in zip(rows, profiles) {
                guard raw.id.utf8.elementsEqual(stored.id.utf8),
                      raw.role.utf8.elementsEqual(stored.kind.rawValue.utf8),
                      raw.createdAtMs == stored.createdAtMs else { return nil }
            }
            if rawActive == nil && active.id != LearnerProfile.defaultProfileId { return nil }
        } else {
            guard profiles == [LearnerProfile.defaultProfile()], active.id == LearnerProfile.defaultProfileId
            else { return nil }
        }
        return ProfileManagementFrame(settingsID: ObjectIdentifier(self), activation: savedWordActivation,
            revision: profileEditorRevision, rawRegistry: rawRegistry, rawActive: rawActive,
            profiles: profiles, active: active)
    }

    /// The legacy default adult can exist before either registry key has been
    /// persisted. Only actual absence qualifies: a wrong-typed object casts
    /// to nil but must never be treated as an untouched installation.
    /// Read-only; the caller separately proves the exact mounted owner/store.
    func hasUntouchedDefaultAdultProfileRegistry() -> Bool {
        guard defaults.object(forKey: Keys.profilesData) == nil,
              defaults.object(forKey: Keys.activeProfileId) == nil,
              let frame = profileManagementFrame(),
              frame.rawRegistry == nil, frame.rawActive == nil,
              frame.profiles == [LearnerProfile.defaultProfile()],
              frame.active == LearnerProfile.defaultProfile(),
              frame.active.id.utf8.elementsEqual(LearnerProfile.defaultProfileId.utf8),
              frame.active.kind == .adult, frame.active.createdAtMs == 0
        else { return false }
        return true
    }

    /// Admits either an explicitly registered profile matching the mounted owner,
    /// or an untouched fresh-install default adult profile (both raw UserDefaults
    /// registry keys genuinely absent, never corrupted or wrong-typed).
    @MainActor
    func admitsMountedProfileAuthority(_ owner: WordGameMountedOwner, adultOnly: Bool = false) -> Bool {
        if adultOnly && owner.kind != .adult { return false }
        let observation = qualifiedStoreRegistrationObservation()
        if let registry = QualifiedStorePathAdmission.registeredIdentities(observation) {
            return registry.active.id.utf8.elementsEqual(owner.profileID.utf8) &&
                registry.active.role == owner.kind.rawValue &&
                registry.active.createdAtMs == owner.createdAtMs
        }
        return hasUntouchedDefaultAdultProfileRegistry() &&
            owner.profileID.utf8.elementsEqual(LearnerProfile.defaultProfileId.utf8) &&
            owner.kind == .adult &&
            owner.createdAtMs == 0
    }

    @MainActor
    func backupRegistryRowsIfAdmitted(_ owner: WordGameMountedOwner) -> [QualifiedStoreRegistryIdentity]? {
        guard owner.kind == .adult else { return nil }
        let observation = qualifiedStoreRegistrationObservation()
        if let registry = QualifiedStorePathAdmission.registeredIdentities(observation) {
            guard registry.active.id.utf8.elementsEqual(owner.profileID.utf8),
                  registry.active.role == owner.kind.rawValue,
                  registry.active.createdAtMs == owner.createdAtMs else { return nil }
            return registry.rows
        }
        guard hasUntouchedDefaultAdultProfileRegistry(),
              owner.profileID.utf8.elementsEqual(LearnerProfile.defaultProfileId.utf8),
              owner.createdAtMs == 0 else { return nil }
        return [.init(id: LearnerProfile.defaultProfileId, role: ProfileKind.adult.rawValue, createdAtMs: 0)]
    }

    /// Capture once for the mounted editor; no role field is editable.
    func captureProfileEditor(_ target: LearnerProfile?) -> ProfileEditorReceipt? {
        guard let frame = profileManagementFrame() else { return nil }
        if let target {
            guard profiles.first(where: { $0.id.utf8.elementsEqual(target.id.utf8) }) == target,
                  target.id == frame.active.id || (!frame.active.isChild && studyPlan == .pro)
            else { return nil }
        } else {
            guard !frame.active.isChild, profiles.count < studyPlan.profileLimit else { return nil }
        }
        return ProfileEditorReceipt(frame: frame, target: target,
            mayDelete: target != nil && !frame.active.isChild && profiles.count > 1)
    }

    func isCurrentProfileEditor(_ receipt: ProfileEditorReceipt) -> Bool {
        receipt == captureProfileEditor(receipt.target)
    }

    @discardableResult
    func saveProfileEditor(_ receipt: ProfileEditorReceipt, name: String, avatar: String, colorHex: String) -> Bool {
        guard isCurrentProfileEditor(receipt) else { return false }
        guard let target = receipt.target else {
            return addProfile(name: name, avatar: avatar, colorHex: colorHex) != nil
        }
        guard let index = profiles.firstIndex(where: { $0.id.utf8.elementsEqual(target.id.utf8) }) else { return false }
        let existing = profiles[index]
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        // Keep the current role; never use a prior editor's role as input.
        profiles[index] = LearnerProfile(
            id: existing.id,
            name: trimmed.isEmpty ? LearnerProfile.defaultName : trimmed,
            avatar: avatar.isEmpty ? existing.avatar : avatar,
            colorHex: colorHex.isEmpty ? existing.colorHex : colorHex,
            kind: existing.kind,
            createdAtMs: existing.createdAtMs
        )
        return true
    }

    @discardableResult
    func deleteProfileFromEditor(_ receipt: ProfileEditorReceipt) -> Bool {
        guard receipt.mayDelete, isCurrentProfileEditor(receipt), let target = receipt.target
        else { return false }
        return deleteProfile(id: target.id)
    }

    /// A profile switch originating in this sheet requires the original live
    /// state, plus parent confirmation for a restricted learner changing owner.
    func captureProfileSwitch(_ target: LearnerProfile) -> ProfileSwitchReceipt? {
        guard let frame = profileManagementFrame(),
              profiles.first(where: { $0.id.utf8.elementsEqual(target.id.utf8) }) == target,
              target.id == frame.active.id || studyPlan == .pro || (frame.active.isChild && !target.isChild)
        else { return nil }
        return ProfileSwitchReceipt(frame: frame, target: target)
    }

    func isCurrentProfileSwitch(_ receipt: ProfileSwitchReceipt) -> Bool {
        receipt == captureProfileSwitch(receipt.target)
    }

    @discardableResult
    func switchProfileFromSheet(_ receipt: ProfileSwitchReceipt, parentConfirmed: Bool = false) -> Bool {
        guard isCurrentProfileSwitch(receipt), !receipt.needsParent || parentConfirmed else { return false }
        switchProfile(to: receipt.target.id)
        return activeProfileId.utf8.elementsEqual(receipt.target.id.utf8)
    }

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
        guard profiles.count > 1, let deleted = profiles.first(where: { $0.id == id }) else { return false }
        profiles.removeAll { $0.id == id }
        clearScopedKeys(for: id)
        defaults.removeObject(forKey: Self.sprinterStorageKey(profileID: deleted.id, createdAtMs: deleted.createdAtMs))
        defaults.removeObject(forKey: Self.ifThenStorageKey(profileID: deleted.id, createdAtMs: deleted.createdAtMs))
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
                // A backup cannot silently remove an existing legacy restriction.
                kind: existing.isChild ? .child : incoming.kind,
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
        // Opening a store is not permission to rewrite historical grammar evidence.
        containersByProfile[profileId] = container
        return container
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

    /// Preserve the existing truncation-to-milliseconds wire convention,
    /// but never trap when a legacy Date cannot be represented by Int64.
    static func backupEpochMilliseconds(_ date: Date) throws -> Int64 {
        let milliseconds = date.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite,
              let exact = Int64(exactly: milliseconds.rounded(.towardZero)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return exact
    }

    /// Read every grammar row from the same owner-scoped, non-writing context
    /// used for the rest of this profile's export. No new schema or restore.
    static func grammarBackupRecords(in context: ModelContext) throws
        -> (topics: [FavoritesBackup.GrammarTopicProgressBackup],
            attempts: [FavoritesBackup.GrammarTestAttemptBackup]) {
        let topics = try context.fetch(FetchDescriptor<GrammarTopicProgressRecord>())
        let attempts = try context.fetch(FetchDescriptor<GrammarTestAttemptRecord>())
        return try projectGrammarBackupRecords(topics: topics, attempts: attempts, context: context)
    }

    static func projectGrammarBackupRecords(topics: [GrammarTopicProgressRecord],
                                            attempts: [GrammarTestAttemptRecord], context: ModelContext) throws
        -> (topics: [FavoritesBackup.GrammarTopicProgressBackup],
            attempts: [FavoritesBackup.GrammarTestAttemptBackup]) {
        func hasIdentity(_ value: String) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard topics.allSatisfy({ $0.modelContext === context && !$0.isDeleted }),
              attempts.allSatisfy({ $0.modelContext === context && !$0.isDeleted }),
              Set(topics.map(\.topicId)).count == topics.count,
              Set(attempts.map(\.id)).count == attempts.count else { throw CocoaError(.fileWriteUnknown) }
        let topicRecords = try topics.map { row -> FavoritesBackup.GrammarTopicProgressBackup in
            guard hasIdentity(row.topicId), hasIdentity(row.unitId), hasIdentity(row.levelId),
                  row.lessonStageMask >= 0, (0...100).contains(row.bestScorePct),
                  row.receptiveMastery.isFinite, (0.0...1.0).contains(row.receptiveMastery),
                  row.productiveMastery.isFinite, (0.0...1.0).contains(row.productiveMastery),
                  row.stabilityDays.isFinite, row.stabilityDays >= 0,
                  row.difficulty.isFinite, (1.0...10.0).contains(row.difficulty),
                  row.repetitions >= 0, row.lapses >= 0 else { throw CocoaError(.fileWriteUnknown) }
            // The existing cross-platform wire uses zero for a missing due
            // date, not a made-up review time. A real date that would collide
            // with that sentinel cannot be represented faithfully.
            let next = try row.nextReviewAt.map { try backupEpochMilliseconds($0) } ?? 0
            guard row.nextReviewAt == nil || next != 0 else { throw CocoaError(.fileWriteUnknown) }
            return .init(topicId: row.topicId, unitId: row.unitId, levelId: row.levelId,
                lessonStageMask: row.lessonStageMask, bestScorePct: row.bestScorePct,
                passed: row.passed, testedOut: row.testedOut, receptiveMastery: row.receptiveMastery,
                productiveMastery: row.productiveMastery, stabilityDays: row.stabilityDays,
                difficulty: row.difficulty, repetitions: row.repetitions, lapses: row.lapses,
                lastReviewedAtMs: try row.lastReviewedAt.map { try backupEpochMilliseconds($0) },
                nextReviewAtMs: next, weakTargetsJson: row.weakTargetsJson,
                updatedAtMs: try backupEpochMilliseconds(row.updatedAt))
        }
        let attemptRecords = try attempts.map { row -> FavoritesBackup.GrammarTestAttemptBackup in
            guard hasIdentity(row.id), hasIdentity(row.scope), hasIdentity(row.targetId),
                  (0...100).contains(row.scorePct), row.totalCount >= 0,
                  (0...row.totalCount).contains(row.correctCount) else { throw CocoaError(.fileWriteUnknown) }
            return .init(id: row.id, scope: row.scope, targetId: row.targetId,
                scorePct: row.scorePct, correctCount: row.correctCount, totalCount: row.totalCount,
                passed: row.passed, missedTargetsJson: row.missedTargetsJson,
                createdAtMs: try backupEpochMilliseconds(row.createdAt))
        }
        // Keep every stored row and its byte-exact identity and opaque
        // target JSON. Deterministic array ordering does not alter evidence.
        return (topicRecords.sorted { $0.topicId.utf8.lexicographicallyPrecedes($1.topicId.utf8) },
                attemptRecords.sorted { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) })
    }

    /// Return only the requested file. A failed query must never look like an empty profile.
    func exportAllProfilesData() throws -> Data {
        let before = qualifiedStoreRegistrationObservation()
        if let registry = QualifiedStorePathAdmission.registeredIdentities(before) {
            guard registry.active.role == ProfileKind.adult.rawValue else { throw CocoaError(.fileWriteUnknown) }
        } else {
            guard hasUntouchedDefaultAdultProfileRegistry() else { throw CocoaError(.fileWriteUnknown) }
        }
        let exportedProfiles = before.observedProfiles
        let activeID = before.observedActiveID
        var usedContainers = Set<ObjectIdentifier>()
        var entries: [FavoritesBackup.ProfileEntryBackup] = []
        var budget = FavoritesBackupImportPreflight.ProfileExportRowBudget()
        for profile in exportedProfiles {
            let container = try modelContainer(for: profile.id)
            guard registeredModelContainerID(for: profile.id) == ObjectIdentifier(container),
                  usedContainers.insert(ObjectIdentifier(container)).inserted,
                  !container.mainContext.hasChanges else { throw CocoaError(.fileWriteUnknown) }
            let ctx = ModelContext(container)
            ctx.autosaveEnabled = false
            // Reject only cardinalities that cannot fit the existing checker.
            // Count using this same owner-scoped context before materializing any
            // rows; include every profile in the cumulative budget.
            let favoriteCount = try ctx.fetchCount(FetchDescriptor<FavoriteItem>())
            let cardCount = try ctx.fetchCount(FetchDescriptor<FlashcardProgress>())
            let logCount = try ctx.fetchCount(FetchDescriptor<DailyStudyLog>())
            let weeklyCount = try ctx.fetchCount(FetchDescriptor<WeeklyChallengeRecord>())
            let topicCount = try ctx.fetchCount(FetchDescriptor<GrammarTopicProgressRecord>())
            let attemptCount = try ctx.fetchCount(FetchDescriptor<GrammarTestAttemptRecord>())
            guard budget.consume(favoriteCount, of: .favorite),
                  budget.consume(cardCount, of: .flashcard),
                  budget.consume(logCount, of: .dailyLog),
                  budget.consume(weeklyCount, of: .weeklyChallenge),
                  budget.consume(topicCount, of: .grammarTopic),
                  budget.consume(attemptCount, of: .grammarAttempt)
            else { throw CocoaError(.fileWriteUnknown) }

            // Positive sentinel limit: the admitted counts are bounded by the
            // checker, so count+1 cannot overflow. Refuse a changed count;
            // never accept the result of a potentially truncating fetch.
            // This is not a transaction guarantee for independent writers.
            func fetchExact<Row: PersistentModel>(_ count: Int) throws -> [Row] {
                var descriptor = FetchDescriptor<Row>()
                descriptor.fetchLimit = count + 1
                let rows = try ctx.fetch(descriptor)
                guard rows.count == count else { throw CocoaError(.fileWriteUnknown) }
                return rows
            }

            let favs: [FavoriteItem] = try fetchExact(favoriteCount)
            let cards: [FlashcardProgress] = try fetchExact(cardCount)
            let logs: [DailyStudyLog] = try fetchExact(logCount)
            let weeklyRows: [WeeklyChallengeRecord] = try fetchExact(weeklyCount)
            let weeklyRecords = weeklyRows.sorted { $0.weekKey < $1.weekKey }
            let topics: [GrammarTopicProgressRecord] = try fetchExact(topicCount)
            let attempts: [GrammarTestAttemptRecord] = try fetchExact(attemptCount)
            let grammar = try Self.projectGrammarBackupRecords(topics: topics, attempts: attempts, context: ctx)
            let favRecords = try favs.map { item in
                FavoritesBackup.Record(
                    entryId: item.entryId,
                    lang: item.lang,
                    headword: item.headword,
                    preview: item.preview,
                    addedAt: try Self.backupEpochMilliseconds(item.addedAt)
                )
            }
            let cardRecords = try cards.map { item in
                FavoritesBackup.FlashcardRecord(
                    entryId: item.entryId,
                    lang: item.lang,
                    headword: item.headword,
                    preview: item.preview,
                    repetitions: item.repetitions,
                    intervalDays: item.intervalDays,
                    easeFactor: item.easeFactor,
                    nextReviewAt: try Self.backupEpochMilliseconds(item.nextReviewAt),
                    masteryStage: item.masteryStage,
                    stabilityDays: item.stabilityDays,
                    lapses: item.lapses,
                    lastReviewedAt: try item.lastReviewedAt.map { try Self.backupEpochMilliseconds($0) },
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
            let weeklyBackupRecords = try weeklyRecords.map { item in
                FavoritesBackup.WeeklyChallengeRecordBackup(
                    weekKey: item.weekKey,
                    bestScore: item.bestScore,
                    bestAccuracy: item.bestAccuracy,
                    attempts: item.attempts,
                    bestStreakDays: item.bestStreakDays,
                    bestWeeklyXp: item.bestWeeklyXp,
                    lastPlayedAt: try Self.backupEpochMilliseconds(item.lastPlayedAt),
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
                    deletedFavoriteIds: deletedFavoriteIds(for: profile.id).sorted(),
                    grammarTopicProgress: grammar.topics,
                    grammarTestAttempts: grammar.attempts
                )
            )
        }
        let after = qualifiedStoreRegistrationObservation()
        guard before.rawProfiles == after.rawProfiles,
              before.rawActiveID.map({ Array($0.utf8) }) == after.rawActiveID.map({ Array($0.utf8) }),
              activeID.utf8.elementsEqual(after.observedActiveID.utf8), before.activation == after.activation,
              entries.count == exportedProfiles.count else { throw CocoaError(.fileWriteUnknown) }
        return try FavoritesBackup.encodeProfiles(profiles: entries, activeProfileId: activeID)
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
        guard let cards = try? context.fetch(FetchDescriptor<FlashcardProgress>()),
              let logs = try? context.fetch(FetchDescriptor<DailyStudyLog>()) else { return }
        let cfg = profileSettingsBackup(for: profileId)
        let placementLvl = cfg.placementLevel.flatMap(CefrLevel.init(rawValue:))
        guard let summary = WordGameEngine.computeSummary(
            progress: cards.map(\.snapshot),
            logs: logs.map(\.snapshot),
            dailyGoal: cfg.dailyGoal,
            lexiconStats: Self.familyLexicon,
            placementLevel: placementLvl,
            placementBaselineWords: cfg.placementBaselineWords
        ) else { return }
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

enum PracticeJournalWrite: Equatable {
    case confirmedLocal, held, malformed, full, conflict, invalid, unconfirmed
}

enum PendingPracticeAdmission: Equatable {
    case added, exactAlreadyPending, conflict, full, invalid
}

/// The separate pending encoding remains the existing JSON receipt array.
/// A malformed/foreign/over-cap row invalidates the whole read, never a prefix.
struct PendingPracticeReceiptJournal: Equatable {
    let pending: [QualifiedPracticeReceipt]
    static let maxBytes = 32_768

    private func valid(ownerID: String) -> Bool {
        pending.count <= PracticeMilestones.maxPendingReceipts &&
            Set(pending.map(\.receiptID)).count == pending.count &&
            pending.allSatisfy { $0.isValid(for: ownerID) }
    }

    static func hasReceiptShape(_ value: Any) -> Bool {
        guard let row = value as? [String: Any] else { return false }
        let fields: Set<String> = ["receiptID", "activityKind", "ownerID", "itemID", "unaided",
                                   "completedAtEpochMs", "localDayKey", "isoWeekKey", "verifiedDurable"]
        return Set(row.keys) == fields && !row.values.contains { $0 is NSNull }
    }

    static func decode(_ data: Data, ownerID: String) -> Self? {
        guard FavoritesBackupImportPreflight.hasStrictJSONShape(data, maxBytes: maxBytes,
                  canonicalIntegerFields: ["itemID", "completedAtEpochMs"], requireASCIIKeys: true),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let rows = raw as? [Any], rows.count <= PracticeMilestones.maxPendingReceipts,
              rows.allSatisfy(hasReceiptShape),
              let decoded = try? JSONDecoder().decode([QualifiedPracticeReceipt].self, from: data)
        else { return nil }
        let journal = Self(pending: decoded)
        return journal.valid(ownerID: ownerID) ? journal : nil
    }

    func encoded(ownerID: String) -> Data? {
        guard valid(ownerID: ownerID),
              let data = try? JSONEncoder().encode(pending),
              Self.decode(data, ownerID: ownerID) == self else { return nil }
        return data
    }

    func admit(_ receipt: QualifiedPracticeReceipt, ownerID: String)
        -> (disposition: PendingPracticeAdmission, journal: Self) {
        guard valid(ownerID: ownerID), receipt.isValid(for: ownerID) else { return (.invalid, self) }
        if let existing = pending.first(where: { $0.receiptID == receipt.receiptID }) {
            return (existing == receipt ? .exactAlreadyPending : .conflict, self)
        }
        guard pending.count < PracticeMilestones.maxPendingReceipts else { return (.full, self) }
        return (.added, Self(pending: pending + [receipt]))
    }

    func merged(with other: [QualifiedPracticeReceipt], ownerID: String) -> Self? {
        let incoming = Self(pending: other)
        guard valid(ownerID: ownerID), incoming.valid(ownerID: ownerID) else { return nil }
        var result = self
        for receipt in other {
            let admission = result.admit(receipt, ownerID: ownerID)
            switch admission.disposition {
            case .added, .exactAlreadyPending: result = admission.journal
            default: return nil
            }
        }
        return result
    }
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
        guard verifiedDurable, Self.canonicalID(receiptID), ownerID.utf8.elementsEqual(expectedOwnerID.utf8),
              Self.canonicalOwner(ownerID), itemID > 0, completedAtEpochMs > 0,
              let day = PracticeMilestones.civilDay(forKey: localDayKey),
              isoWeekKey == PracticeMilestones.isoWeekKey(civilDay: day) else { return false }
        return true
    }

    static func canonicalID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (33...126).contains($0) && $0 != 44 && $0 != 59 && $0 != 124
        }
    }

    private static func canonicalOwner(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

/// Local receipts only. A repeat of an already completed card cannot add another item.
/// The calendar day and ISO week use the device time zone, including DST changes.
struct PracticeMilestones: Codable, Equatable {
    static let goalLadder = [5, 10, 15, 25, 35, 50]
    static let maxAppliedReceipts = 64
    static let maxPendingReceipts = 32

    enum CodingKeys: String, CodingKey, CaseIterable {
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
        let decodedItems = try c.decodeIfPresent([Int64].self, forKey: .items) ?? []
        guard Set(decodedItems).count == decodedItems.count else {
            throw DecodingError.dataCorruptedError(forKey: .items, in: c, debugDescription: "Duplicate milestone item")
        }
        items = Set(decodedItems)
        independent = try c.decodeIfPresent(Int.self, forKey: .independent) ?? 0
        goal = try c.decode(Int.self, forKey: .goal)
        previous = try c.decodeIfPresent([Counts].self, forKey: .previous) ?? []
        lastObservedEpochMs = try c.decodeIfPresent(Int64.self, forKey: .lastObservedEpochMs) ?? 0
        missedSessions = try c.decodeIfPresent(Int.self, forKey: .missedSessions) ?? 0
        missedDays = try c.decodeIfPresent(Int.self, forKey: .missedDays) ?? 0
        let ids = try c.decodeIfPresent([String].self, forKey: .appliedReceiptIDs) ?? []
        guard Set(ids).count == ids.count else {
            throw DecodingError.dataCorruptedError(forKey: .appliedReceiptIDs, in: c, debugDescription: "Duplicate receipt marker")
        }
        appliedReceiptIDs = Set(ids)
        if let order = try c.decodeIfPresent([String].self, forKey: .appliedReceiptOrder) {
            guard Set(order).count == order.count, Set(order) == appliedReceiptIDs else {
                throw DecodingError.dataCorruptedError(forKey: .appliedReceiptOrder, in: c, debugDescription: "Ambiguous receipt marker order")
            }
            appliedReceiptOrder = order
        } else {
            appliedReceiptOrder = appliedReceiptIDs.sorted()
        }
        pendingReceipts = try c.decodeIfPresent([QualifiedPracticeReceipt].self, forKey: .pendingReceipts) ?? []
    }

    static func decodeStrict(_ data: Data, ownerID: String) -> Self? {
        let required: Set<String> = ["day", "weekDays", "until", "items", "independent", "goal", "previous"]
        let allowed = Set(CodingKeys.allCases.map(\.rawValue))
        guard FavoritesBackupImportPreflight.hasStrictJSONShape(data, maxBytes: 16_384,
                  canonicalIntegerFields: ["weekDays", "items", "independent", "goal", "completed",
                                           "lastObservedEpochMs", "missedSessions", "missedDays",
                                           "itemID", "completedAtEpochMs"],
                  requireASCIIKeys: true),
              let raw = try? JSONSerialization.jsonObject(with: data), let object = raw as? [String: Any],
              required.isSubset(of: Set(object.keys)), Set(object.keys).isSubset(of: allowed),
              !object.values.contains(where: { $0 is NSNull }),
              let previous = object["previous"] as? [[String: Any]],
              previous.allSatisfy({ Set($0.keys) == Set(["completed", "independent"]) })
        else { return nil }
        if let rawPending = object["pendingReceipts"] {
            guard let rows = rawPending as? [Any], rows.count <= maxPendingReceipts,
                  rows.allSatisfy(PendingPracticeReceiptJournal.hasReceiptShape) else { return nil }
        }
        guard let decoded = try? JSONDecoder().decode(Self.self, from: data), decoded.valid,
              decoded.pendingReceipts.allSatisfy({ $0.isValid(for: ownerID) }) else { return nil }
        return decoded
    }

    private static let maxEpochMilliseconds: Int64 = 253_402_300_799_999
    private static let minExpiryMilliseconds: Int64 = -62_135_769_600_000

    static func epochMilliseconds(_ date: Date) -> Int64? {
        guard let value = expiryMilliseconds(date), value > 0 else { return nil }
        return value
    }

    private static func expiryMilliseconds(_ date: Date) -> Int64? {
        // Existing legacy no-grant sentinel is valid, not a future expiry.
        if date == .distantPast { return minExpiryMilliseconds }
        let value = (date.timeIntervalSince1970 * 1000).rounded(.down)
        guard value.isFinite, value >= Double(minExpiryMilliseconds),
              value <= Double(maxEpochMilliseconds) else { return nil }
        return Int64(value)
    }

    private static func validCivilDay(_ date: Date) -> Bool {
        guard date.timeIntervalSinceReferenceDate.isFinite,
              abs(date.timeIntervalSinceReferenceDate) < 1_000_000_000_000 else { return false }
        return (1...9999).contains(civilCalendar.component(.year, from: date)) &&
            civilCalendar.startOfDay(for: date) == date
    }

    private var validClockAndCounters: Bool {
        (0...Self.maxEpochMilliseconds).contains(lastObservedEpochMs) &&
            (0...99).contains(missedSessions) && (0...3650).contains(missedDays)
    }

    static func civilDay(forKey key: String) -> Date? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || (48...57).contains($0.element) }),
              let year = Int(String(decoding: bytes[0..<4], as: UTF8.self)),
              let month = Int(String(decoding: bytes[5..<7], as: UTF8.self)),
              let day = Int(String(decoding: bytes[8..<10], as: UTF8.self)),
              (1...9999).contains(year), let candidate = civilCalendar.date(from: DateComponents(year: year, month: month, day: day))
        else { return nil }
        let components = civilCalendar.dateComponents([.year, .month, .day], from: candidate)
        return components.year == year && components.month == month && components.day == day ? candidate : nil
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
        isoWeekKey(civilDay: localDay(now))
    }

    static func isoWeekKey(civilDay: Date) -> String {
        let comps = civilCalendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: civilDay)
        return String(format: "%04d-W%02d", comps.yearForWeekOfYear ?? 0, comps.weekOfYear ?? 0)
    }

    var valid: Bool {
        Self.validCivilDay(day) && Self.expiryMilliseconds(until) != nil && validClockAndCounters &&
            (1...7).contains(weekDays) &&
            weekDays <= (Self.civilCalendar.component(.weekday, from: day) + 5) % 7 + 1 && goal > 0 && (1...50).contains(items.count) &&
            items.allSatisfy { $0 > 0 } && (0...items.count).contains(independent) &&
            previous.count <= 2 && previous.allSatisfy {
                (1...50).contains($0.completed) && (0...$0.completed).contains($0.independent)
            } && appliedReceiptIDs.count <= Self.maxAppliedReceipts &&
            appliedReceiptIDs.allSatisfy(QualifiedPracticeReceipt.canonicalID) &&
            appliedReceiptOrder.count == appliedReceiptIDs.count && Set(appliedReceiptOrder) == appliedReceiptIDs &&
            pendingReceipts.count <= Self.maxPendingReceipts &&
            Set(pendingReceipts.map(\.receiptID)).count == pendingReceipts.count &&
            pendingReceipts.allSatisfy { $0.isValid(for: $0.ownerID) }
    }

    mutating func record(now: Date, id: Int64, unaided: Bool, target: Int) {
        guard let nowMs = Self.epochMilliseconds(now), id > 0, target > 0,
              Self.validCivilDay(day), Self.expiryMilliseconds(until) != nil, validClockAndCounters,
              (0...7).contains(weekDays) else { return }
        let cal = Self.civilCalendar
        let today = Self.localDay(now)
        guard today >= day else { return }
        // Monotonic floor prevents backward clock skew from re-granting or extending expiry.
        if lastObservedEpochMs > 0 && nowMs < lastObservedEpochMs { return }
        let fresh = today > day
        guard fresh || (items.count < 50 && !items.contains(id)) else { return }
        let dayGap = Int((today.timeIntervalSince(day) / 86_400).rounded())
        let sameWeek = cal.isDate(day, equalTo: today, toGranularity: .weekOfYear)
        let effectiveWeekDays = sameWeek ? weekDays : 0
        let earns = ((fresh || items.isEmpty) && effectiveWeekDays == 2) ||
            (fresh ? 1 : items.count + 1) == 50
        if earns && Self.expiryMilliseconds(now.addingTimeInterval(86_400)) == nil { return }
        if target != goal || dayGap > 1 {
            previous = []
        } else if fresh && !items.isEmpty {
            previous = Array((previous + [Counts(completed: items.count, independent: independent)]).suffix(2))
        }
        if dayGap > 1 { missedDays = min(3650, missedDays + min(dayGap - 1, 3650)) }
        if !sameWeek { weekDays = 0 }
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

    /// No bounded queue eviction or assumption that an ID-only applied marker
    /// proves this exact receipt payload. Held rows remain present.
    @discardableResult
    mutating func enqueuePendingReceipt(_ receipt: QualifiedPracticeReceipt, expectedOwnerID: String) -> PendingPracticeAdmission {
        let admission = PendingPracticeReceiptJournal(pending: pendingReceipts).admit(receipt, ownerID: expectedOwnerID)
        if admission.disposition == .added { pendingReceipts = admission.journal.pending }
        return admission.disposition
    }

    mutating func replayPendingReceipts(expectedOwnerID: String, target: Int, observedAt: Date = Date()) {
        let journal = PendingPracticeReceiptJournal(pending: pendingReceipts)
        guard let validated = journal.merged(with: [], ownerID: expectedOwnerID) else { return }
        for receipt in validated.pending {
            if applyQualifiedReceipt(receipt, expectedOwnerID: expectedOwnerID, target: target, observedAt: observedAt) {
                pendingReceipts.removeAll { $0 == receipt }
            }
        }
    }

    @discardableResult
    mutating func applyQualifiedReceipt(_ receipt: QualifiedPracticeReceipt, expectedOwnerID: String,
                                        target: Int, observedAt: Date = Date()) -> Bool {
        guard receipt.isValid(for: expectedOwnerID), !appliedReceiptIDs.contains(receipt.receiptID),
              let observedMs = Self.epochMilliseconds(observedAt),
              receipt.completedAtEpochMs <= observedMs, receipt.localDayKey == Self.localDayKey(observedAt),
              target > 0 else { return false }
        if lastObservedEpochMs > 0 && receipt.completedAtEpochMs < lastObservedEpochMs { return false }
        let date = Date(timeIntervalSince1970: Double(receipt.completedAtEpochMs) / 1000.0)
        guard Self.localDay(date) >= day, receipt.localDayKey == Self.localDayKey(date),
              receipt.isoWeekKey == Self.isoWeekKey(date) else { return false }
        var next = self
        next.record(now: date, id: receipt.itemID, unaided: receipt.unaided, target: target)
        guard next != self, next.valid else { return false }
        next.appliedReceiptIDs.insert(receipt.receiptID)
        next.appliedReceiptOrder.append(receipt.receiptID)
        while next.appliedReceiptOrder.count > Self.maxAppliedReceipts {
            let evicted = next.appliedReceiptOrder.removeFirst()
            next.appliedReceiptIDs.remove(evicted)
        }
        next.missedSessions = 0
        next.lastObservedEpochMs = max(next.lastObservedEpochMs, receipt.completedAtEpochMs)
        self = next
        return true
    }

    mutating func observeClock(nowEpochMs: Int64) {
        guard (1...Self.maxEpochMilliseconds).contains(nowEpochMs), validClockAndCounters else { return }
        lastObservedEpochMs = max(lastObservedEpochMs, nowEpochMs)
    }

    mutating func recordMissedPlannedSession(nowEpochMs: Int64) {
        guard (1...Self.maxEpochMilliseconds).contains(nowEpochMs), validClockAndCounters,
              lastObservedEpochMs == 0 || nowEpochMs >= lastObservedEpochMs else { return }
        lastObservedEpochMs = max(lastObservedEpochMs, nowEpochMs)
        missedSessions = min(missedSessions + 1, 99)
    }

    mutating func observeCalendarDays(now: Date) {
        guard let nowMs = Self.epochMilliseconds(now), Self.validCivilDay(day), validClockAndCounters,
              lastObservedEpochMs == 0 || nowMs >= lastObservedEpochMs else { return }
        let today = Self.localDay(now)
        guard today > day else { return }
        let lastObsDay = lastObservedEpochMs > 0
            ? Self.localDay(Date(timeIntervalSince1970: Double(lastObservedEpochMs) / 1000.0))
            : day
        let baseDay = (lastObsDay > day && lastObsDay <= today) ? lastObsDay : day
        let gap = Int((today.timeIntervalSince(baseDay) / 86_400).rounded())
        if gap > 0 { missedDays = min(missedDays + min(gap, 3650), 3650) }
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
        guard (1...Self.maxEpochMilliseconds).contains(nowEpochMs), valid,
              let untilMs = Self.expiryMilliseconds(until), untilMs > 0 else { return false }
        return max(nowEpochMs, lastObservedEpochMs) < untilMs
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
