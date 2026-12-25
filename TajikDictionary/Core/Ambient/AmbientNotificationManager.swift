import Foundation
import SwiftData
import UserNotifications
import UIKit

/// Bounded, neutral local reminder planning. A stable civil-day anchor avoids
/// resetting a two-day or weekly cadence on every foreground reschedule.
enum AmbientLessonSchedulePlan {
    static let legacyRequestId = "zabonomuz_daily_micro_lesson"
    private static let prefix = legacyRequestId + ".neutral."
    static let maxRequests = 7

    static func owns(_ identifier: String) -> Bool {
        if identifier == legacyRequestId { return true }
        guard identifier.hasPrefix(prefix) else { return false }
        let pieces = identifier.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 2, let generation = UUID(uuidString: String(pieces[0])),
              generation.uuidString.lowercased() == String(pieces[0]),
              let index = Int(pieces[1]), String(index) == String(pieces[1]) else { return false }
        return (0..<maxRequests).contains(index)
    }

    static func identifiers(generation: UUID, count: Int) -> [String] {
        guard (0...maxRequests).contains(count) else { return [] }
        return (0..<count).map { prefix + generation.uuidString.lowercased() + "." + String($0) }
    }

    static func dates(
        now: Date, calendar input: Calendar, hour requestedHour: Int, minute: Int, intervalDays: Int
    ) -> [Date] {
        guard [1, 2, 7].contains(intervalDays), (0..<24).contains(requestedHour),
              (0..<60).contains(minute) else { return [] }
        // A Gregorian civil-day recurrence is stable across locale preferences;
        // the actual trigger still uses the user's current local time zone.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = input.timeZone
        let hour = ZeroWillpowerEngine.isQuietHour(requestedHour)
            ? ZeroWillpowerEngine.quietEndHour + 1 : requestedHour
        let start = calendar.startOfDay(for: now)
        guard let reference = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1)),
              let horizon = calendar.date(byAdding: .day, value: maxRequests, to: now)
        else { return [] }

        var result: [Date] = []
        for offset in 0...maxRequests {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                  let days = calendar.dateComponents([.day], from: reference, to: day).day,
                  days % intervalDays == 0,
                  let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0,
                                           of: day, matchingPolicy: .nextTime,
                                           repeatedTimePolicy: .first, direction: .forward),
                  calendar.isDate(fire, inSameDayAs: day), fire > now, fire <= horizon,
                  !ZeroWillpowerEngine.isQuietHour(calendar.component(.hour, from: fire))
            else { continue }
            result.append(fire)
            if result.count == maxRequests { break }
        }
        return result
    }

    enum EngagementPrompt: Int, Equatable {
        case vocabulary = 0
        case lesson = 1
        case botPractice = 2

        var localizedBody: String {
            switch self {
            case .vocabulary: return AppLanguage.localized("Take a minute to practice words.")
            case .lesson: return AppLanguage.localized("Try a short lesson or homework practice.")
            case .botPractice: return AppLanguage.localized("Practice a duel with the bot.")
            }
        }
    }

    // A stable civil-date slot, not a learner score, due count, or inferred
    // notification engagement. Restricted/unknown learners receive generic practice.
    static func engagementPrompt(for date: Date, calendar input: Calendar,
                                 adult: Bool) -> EngagementPrompt {
        guard adult else { return .vocabulary }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = input.timeZone
        // Rebuild the observed local civil date in UTC, so DST or historically
        // skipped local dates do not alter its Gregorian ordinal (Android LocalDate).
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = TimeZone(secondsFromGMT: 0)!
        let localDate = calendar.dateComponents([.year, .month, .day], from: date)
        guard let reference = civil.date(from: DateComponents(year: 2001, month: 1, day: 1)),
              let observed = civil.date(from: localDate),
              let ordinal = civil.dateComponents([.day], from: reference, to: observed).day
        else { return .vocabulary }
        return EngagementPrompt(rawValue: (ordinal % 3 + 3) % 3) ?? .vocabulary
    }

    static func authorizationAllowsSchedule(_ status: UNAuthorizationStatus) -> Bool {
        status == .authorized || status == .provisional || status == .ephemeral
    }
}

/// Each schedule attempt owns only its own unique request identifiers. An
/// obsolete permission query or add completion cannot overwrite a successor.
struct AmbientLessonGeneration {
    private var current: UUID? = nil

    mutating func begin() -> UUID {
        let next = UUID()
        current = next
        return next
    }

    func matches(_ generation: UUID) -> Bool {
        current == generation
    }
}

/// The application preference is distinct from OS authorization. A revision
/// changes even across an OFF -> ON or owner-away-and-back transition.
struct AmbientReminderPreferences: Equatable {
    let revision: UUID
    let enabled: Bool
    let anchor: RoutineAnchor
    let cadence: NotificationCadence
    let lockScreenPrivate: Bool
}

struct AmbientReminderPermissionScope: Equatable {
    let owner: WordGameMountedOwner
    let visit: UUID
    let localeRevision: UUID
    let preferenceRevision: UUID
}

/// Retiring authority never releases the outstanding OS request early.
/// Only its exact completion can drain the latch and allow a successor.
struct AmbientReminderPermissionGate<Scope: Equatable> {
    struct Request: Equatable {
        let id: UUID
        let scope: Scope
    }

    private(set) var outstanding: Request?
    private(set) var authorizedRequest: Request?

    mutating func begin(rendered: Scope?, current: Scope?, foreground: Bool) -> Request? {
        guard outstanding == nil, foreground, let rendered, rendered == current else { return nil }
        let request = Request(id: UUID(), scope: rendered)
        outstanding = request
        authorizedRequest = request
        return request
    }

    func permits(_ request: Request, current: Scope?, foreground: Bool) -> Bool {
        foreground && outstanding == request && authorizedRequest == request && current == request.scope
    }

    mutating func retire() { authorizedRequest = nil }

    mutating func finish(_ request: Request, current: Scope?, foreground: Bool, granted: Bool) -> Bool {
        guard outstanding == request else { return false }
        let accepted = granted && permits(request, current: current, foreground: foreground)
        outstanding = nil
        authorizedRequest = nil
        return accepted
    }
}

/// Process-local one-shot witness, armed only by confirmed intro completion.
struct IntroReminderPermissionGate {
    enum Phase: Equatable { case awaitingDismissal, awaitingMount, waiting, checking, prompting, granted }
    struct Completion: Equatable {
        let id: UUID
        let owner: WordGameMountedOwner
        let preferenceRevision: UUID
        let language: AppLanguage
    }
    struct Receipt: Equatable {
        let completion: Completion
        let visit: UUID
        var scope: AmbientReminderPermissionScope {
            .init(owner: completion.owner, visit: visit, localeRevision: completion.id,
                  preferenceRevision: completion.preferenceRevision)
        }
    }

    private(set) var completion: Completion?
    private(set) var receipt: Receipt?
    private(set) var phase: Phase?
    private var didArm = false

    mutating func arm(_ completion: Completion) {
        guard !didArm, self.completion == nil else { return }
        didArm = true
        self.completion = completion
        phase = .awaitingDismissal
    }

    mutating func dismiss(_ completion: Completion) -> Bool {
        guard self.completion == completion, phase == .awaitingDismissal else { return false }
        phase = .awaitingMount
        return true
    }

    // Only the explicit cover's real dismissal AND a mounted foreground root
    // can produce a visit receipt. No pre-dismissal visit can be inherited.
    mutating func bind(_ completion: Completion, visit: UUID?, foreground: Bool) -> Receipt? {
        guard self.completion == completion, phase == .awaitingMount, foreground, let visit else { return nil }
        let next = Receipt(completion: completion, visit: visit)
        receipt = next
        phase = .waiting
        return next
    }

    var awaitingOwnCoverReturn: Bool { phase == .awaitingDismissal || phase == .awaitingMount }

    func matches(_ receipt: Receipt, phase: Phase) -> Bool {
        self.receipt == receipt && self.phase == phase
    }

    mutating func transition(_ receipt: Receipt, from: Phase, to: Phase) -> Bool {
        guard matches(receipt, phase: from) else { return false }
        switch (from, to) {
        case (.waiting, .checking), (.checking, .prompting), (.prompting, .granted):
            break
        default: return false
        }
        self.phase = to
        return true
    }

    /// A system prompt may briefly deactivate the application. Waiting and
    /// pre-prompt checks do not inherit that exception.
    var survivesTransientInactive: Bool { phase == .prompting || phase == .granted }

    mutating func retire() {
        completion = nil
        receipt = nil
        phase = nil
    }
}

struct AmbientReminderScheduleAuthority: Equatable {
    let preferences: AmbientReminderPreferences
    let owner: WordGameMountedOwner?
    let repository: ObjectIdentifier?
    let rootVisit: UUID?
    let language: AppLanguage

    var eligible: Bool {
        preferences.enabled && owner != nil && repository != nil && rootVisit != nil
    }
}

enum AmbientReminderForeground {
    static func permits(sceneActive: Bool, applicationActive: Bool, sceneCount: Int,
                        foregroundScene: Bool, keyWindowCount: Int) -> Bool {
        sceneActive && applicationActive && sceneCount == 1 && foregroundScene && keyWindowCount == 1
    }

    @MainActor
    static func isCurrent(sceneActive: Bool) -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.count == 1 ? scenes.first : nil
        return permits(sceneActive: sceneActive, applicationActive: UIApplication.shared.applicationState == .active,
                       sceneCount: scenes.count, foregroundScene: scene?.activationState == .foregroundActive,
                       keyWindowCount: scene?.windows.filter(\.isKeyWindow).count ?? 0)
    }
}

struct AmbientReminderTaskKey: Equatable {
    let authority: AmbientReminderScheduleAuthority
    let foreground: Bool
    let foregroundRevision: UUID
}

enum AmbientReminderScheduleDisposition: Equatable {
    case cancel, preserve, replace

    static func choose(eligible: Bool, foreground: Bool, sameStableAuthority: Bool) -> Self {
        if !eligible { return .cancel }
        if foreground { return .replace }
        return sameStableAuthority ? .preserve : .cancel
    }
}

/// Manages local practice reminders; interactive review is withheld until ownership is verified.
@MainActor
final class AmbientNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AmbientNotificationManager()

    static let categoryId = "AMBIENT_MICRO_LESSON"
    static let knowActionId = "KNOW_WORD"
    static let revealActionId = "REVEAL_MEANING"
    private static let trialReminderRequestId = "zabonomuz_trial_end_reminder"
    private var lessonGeneration = AmbientLessonGeneration()
    private var lessonRequestIds: [String] = []
    private var activeLessonAuthority: AmbientReminderScheduleAuthority?
    private var stableLessonAuthority: AmbientReminderScheduleAuthority?
    private var explicitPermissionID: UUID?

    private override init() {
        super.init()
    }

    func registerCategoryAndDelegate() {
        let category = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: AppLanguage.localized("1-minute language card"),
            options: []
        )
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task { @MainActor in
            // Keep categories installed by unrelated app features.
            let existing = await center.notificationCategories()
            var categories = Set(existing.filter { $0.identifier != Self.categoryId })
            categories.insert(category)
            center.setNotificationCategories(categories)
        }
    }

    /// Call only from a direct, current user permission choice. Background
    /// schedule refreshes never invoke this or prompt for OS authorization.
    func requestLessonAuthorizationFromExplicitAction(stillCurrent: @MainActor () -> Bool) async -> Bool {
        // The caller captures the exact direct user action, mounted owner and
        // generation before awaiting. A cancelled or superseded action must
        // never initiate a prompt or advertise permission success.
        guard explicitPermissionID == nil, !Task.isCancelled, stillCurrent() else { return false }
        let permissionID = UUID()
        explicitPermissionID = permissionID
        defer { if explicitPermissionID == permissionID { explicitPermissionID = nil } }
        let center = UNUserNotificationCenter.current()
        let authorization = await center.notificationSettings()
        guard !Task.isCancelled, stillCurrent() else { return false }
        let status = authorization.authorizationStatus
        guard status == .notDetermined else {
            return AmbientLessonSchedulePlan.authorizationAllowsSchedule(status)
        }
        guard !Task.isCancelled, stillCurrent() else { return false }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard !Task.isCancelled, stillCurrent() else { return false }
        return granted
    }

    /// Only a freshly completed intro may call this one-shot path. Share the
    /// explicit-action OS request latch; existing grants/denials are not consent
    /// to enable the local preference and must not trigger another prompt.
    func requestLessonAuthorizationAfterIntro(stillCurrent: @MainActor () -> Bool,
                                              willPrompt: @MainActor () -> Bool,
                                              didReturnPrompt: @MainActor () -> Bool) async -> Bool {
        guard explicitPermissionID == nil, !Task.isCancelled, stillCurrent() else { return false }
        let permissionID = UUID()
        explicitPermissionID = permissionID
        defer { if explicitPermissionID == permissionID { explicitPermissionID = nil } }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings()
        #if DEBUG
        print("[IntroReminder] OS status: \(status.authorizationStatus.rawValue)")
        #endif
        guard status.authorizationStatus == .notDetermined, !Task.isCancelled,
              stillCurrent(), willPrompt() else { return false }
        #if DEBUG
        print("[IntroReminder] requesting OS permission")
        #endif
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted, !Task.isCancelled, didReturnPrompt() else { return false }
        let confirmed = await center.notificationSettings()
        // A successful OS result can arrive while its own sheet is leaving.
        // The caller must independently confirm current foreground and owner
        // before writing the local preference.
        return !Task.isCancelled && AmbientLessonSchedulePlan.authorizationAllowsSchedule(confirmed.authorizationStatus)
    }

    private func cancelLessonRequests(_ center: UNUserNotificationCenter, ids: [String]) {
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    private func currentLessonGeneration(_ generation: UUID, stillCurrent: @MainActor () -> Bool) -> Bool {
        lessonGeneration.matches(generation) && !Task.isCancelled && stillCurrent()
    }

    /// Explicit OFF is synchronous with the stored preference; no repository,
    /// foreground callback, or later scheduling result can keep known IDs alive.
    func revokeLessonImmediately(rootVisit: UUID? = nil) {
        if let rootVisit, activeLessonAuthority?.rootVisit != rootVisit { return }
        _ = lessonGeneration.begin()
        cancelLessonRequests(UNUserNotificationCenter.current(),
                             ids: lessonRequestIds + [AmbientLessonSchedulePlan.legacyRequestId])
        lessonRequestIds = []
        activeLessonAuthority = nil
        stableLessonAuthority = nil
    }

    func scheduleDailyLesson(
        key: AmbientReminderTaskKey,
        stillCurrent: @MainActor () -> Bool,
        onAuthorizationUnavailable: @MainActor () -> Void
    ) async {
        guard !Task.isCancelled, stillCurrent() else { return }
        let authority = key.authority
        let disposition = AmbientReminderScheduleDisposition.choose(
            eligible: authority.eligible, foreground: key.foreground,
            sameStableAuthority: stableLessonAuthority == authority
        )
        // Backgrounding alone must not erase already accepted neutral reminders.
        // Any owner/preferences/repository invalidation does revoke them.
        guard disposition != .preserve else { return }
        let generation = lessonGeneration.begin()
        let center = UNUserNotificationCenter.current()
        activeLessonAuthority = authority
        stableLessonAuthority = nil
        cancelLessonRequests(center, ids: lessonRequestIds + [AmbientLessonSchedulePlan.legacyRequestId])
        lessonRequestIds = []

        let pending = await center.pendingNotificationRequests()
        guard currentLessonGeneration(generation, stillCurrent: stillCurrent) else { return }
        cancelLessonRequests(center, ids: pending.map(\.identifier).filter(AmbientLessonSchedulePlan.owns))
        let delivered = await center.deliveredNotifications()
        guard currentLessonGeneration(generation, stillCurrent: stillCurrent) else { return }
        cancelLessonRequests(center, ids: delivered.map { $0.request.identifier }.filter(AmbientLessonSchedulePlan.owns))
        guard disposition == .replace else { return }

        let authorization = await center.notificationSettings()
        guard currentLessonGeneration(generation, stillCurrent: stillCurrent) else { return }
        guard AmbientLessonSchedulePlan.authorizationAllowsSchedule(authorization.authorizationStatus) else {
            // Read permission only. Never prompt from a Root refresh.
            onAuthorizationUnavailable()
            return
        }

        // No dictionary lookup, word, profile data, or legacy interaction
        // enters this neutral, bounded local notification.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        let dates = AmbientLessonSchedulePlan.dates(
            now: Date(), calendar: calendar, hour: authority.preferences.anchor.defaultHour,
            minute: authority.preferences.anchor.defaultMinute, intervalDays: authority.preferences.cadence.intervalDays
        )
        let ids = AmbientLessonSchedulePlan.identifiers(generation: generation, count: dates.count)
        guard ids.count == dates.count, currentLessonGeneration(generation, stillCurrent: stillCurrent) else { return }
        lessonRequestIds = ids

        var allAccepted = true
        for (id, date) in zip(ids, dates) {
            guard currentLessonGeneration(generation, stillCurrent: stillCurrent) else {
                cancelLessonRequests(center, ids: ids)
                return
            }
            let content = UNMutableNotificationContent()
            content.title = AppLanguage.localized("Today")
            content.body = AmbientLessonSchedulePlan.engagementPrompt(
                for: date, calendar: calendar, adult: authority.owner?.kind == .adult
            ).localizedBody
            content.categoryIdentifier = Self.categoryId
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            components.timeZone = calendar.timeZone
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
            do {
                try await center.add(request)
            } catch {
                allAccepted = false
            }
            if !currentLessonGeneration(generation, stillCurrent: stillCurrent) {
                cancelLessonRequests(center, ids: ids)
                return
            }
        }
        guard currentLessonGeneration(generation, stillCurrent: stillCurrent) else {
            cancelLessonRequests(center, ids: ids)
            return
        }
        // Partial admission is not a completed stable schedule. Retire that
        // generation rather than claiming background preservation.
        if allAccepted { stableLessonAuthority = authority }
        else {
            cancelLessonRequests(center, ids: ids)
            lessonRequestIds = []
        }
    }

    nonisolated static func trialReminderDelaySeconds(trialDays: Int = 7, leadDays: Int = 2) -> TimeInterval {
        TimeInterval(max(1, trialDays - leadDays)) * 86_400
    }

    /// Schedules a local reminder 2 days before a 7-day trial converts (honest monetization policy).
    func scheduleTrialReminder(afterSeconds delay: TimeInterval = trialReminderDelaySeconds()) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.trialReminderRequestId])
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(BrandConfig.appDisplayName) Plus"
        content.body = AppLanguage.localized("Your free trial renews in 2 days — manage anytime in App Store subscriptions.")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(60, delay), repeats: false)
        let request = UNNotificationRequest(identifier: Self.trialReminderRequestId, content: content, trigger: trigger)
        try? await center.add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        // Ignore all responses, including previously delivered legacy actions.
        // A reminder does not carry current-learner review authority.
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
