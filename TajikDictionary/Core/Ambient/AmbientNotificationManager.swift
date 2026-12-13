import Foundation
import SwiftData
import UserNotifications

/// Manages 3-second interactive notification micro-lessons with zero-willpower background actions.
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
        let knowAction = UNNotificationAction(
            identifier: Self.knowActionId,
            title: AppLanguage.localized("I know ✓"),
            options: []
        )
        let revealAction = UNNotificationAction(
            identifier: Self.revealActionId,
            title: AppLanguage.localized("Show meaning"),
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.categoryId,
            actions: [knowAction, revealAction],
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
        repository: DictionaryRepository,
        studyMode: DictionaryMode
    ) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.requestId])
        guard enabled else { return }

        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }

        let candidates = (try? repository.learningCandidates(mode: studyMode, limit: 15)) ?? []
        guard let pick = candidates.first else { return }

        var hour = anchor.defaultHour
        if ZeroWillpowerEngine.isQuietHour(hour) {
            hour = ZeroWillpowerEngine.quietEndHour + 1
        }
        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = anchor.defaultMinute

        let content = UNMutableNotificationContent()
        content.title = lockScreenPrivate ? AppLanguage.localized("Today") : pick.headword
        content.subtitle = lockScreenPrivate ? pick.headword : ""
        content.body = lockScreenPrivate
            ? AppLanguage.localized("Tap and hold to practice")
            : "\(pick.preview) — Do you remember its meaning?"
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
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let entryId = (userInfo["entryId"] as? Int64) ?? Int64((userInfo["entryId"] as? Int) ?? 0)
        let lang = (userInfo["lang"] as? String) ?? "tg"
        let headword = (userInfo["headword"] as? String) ?? ""
        let preview = (userInfo["preview"] as? String) ?? ""
        let actionId = response.actionIdentifier

        Task { @MainActor in
            if entryId > 0, !headword.isEmpty, actionId == Self.knowActionId || actionId == Self.revealActionId {
                let settings = SettingsStore()
                if let ctx = settings.activeModelContainer?.mainContext {
                    settings.recordAmbientReview(
                        entryId: entryId,
                        lang: lang,
                        headword: headword,
                        preview: preview,
                        knewIt: actionId == Self.knowActionId,
                        context: ctx
                    )
                    settings.notificationCadence = .daily
                    settings.ignoredNotificationCount = 0
                }
            }
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
