import Foundation
import SwiftData
import UserNotifications

/// Manages local practice reminders; interactive review is withheld until ownership is verified.
@MainActor
final class AmbientNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AmbientNotificationManager()

    static let categoryId = "AMBIENT_MICRO_LESSON"
    static let knowActionId = "KNOW_WORD"
    static let revealActionId = "REVEAL_MEANING"
    private static let requestId = "zabonomuz_daily_micro_lesson"
    private static let trialReminderRequestId = "zabonomuz_trial_end_reminder"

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
        center.setNotificationCategories([category])
        center.delegate = self
    }

    func scheduleDailyLesson(
        enabled: Bool,
        anchor: RoutineAnchor,
        cadence: NotificationCadence,
        lockScreenPrivate: Bool,
        repository: DictionaryRepository?,
        studyMode: DictionaryMode
    ) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestId])
        guard enabled, let repository else { return }

        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted, !Task.isCancelled else { return }

        let candidates = (try? await repository.learningCandidates(mode: studyMode, limit: 15)) ?? []
        guard !Task.isCancelled, let pick = candidates.first else { return }

        var hour = anchor.defaultHour
        if ZeroWillpowerEngine.isQuietHour(hour) {
            hour = ZeroWillpowerEngine.quietEndHour + 1
        }
        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = anchor.defaultMinute

        let content = UNMutableNotificationContent()
        content.title = lockScreenPrivate ? AppLanguage.localized("Today") : pick.headword
        content.subtitle = ""
        content.body = AppLanguage.localized("Practice")
        content.categoryIdentifier = Self.categoryId
        content.userInfo = [
            "entryId": pick.entryId,
            "lang": pick.language.rawValue,
            "headword": pick.headword,
            "preview": pick.preview,
            "cadenceIntervalDays": cadence.intervalDays,
        ]

        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)
        let request = UNNotificationRequest(identifier: Self.requestId, content: content, trigger: trigger)
        try? await center.add(request)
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
