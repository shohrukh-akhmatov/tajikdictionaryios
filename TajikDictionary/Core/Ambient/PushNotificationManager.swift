import FirebaseCore
import FirebaseMessaging
import Foundation
import UIKit
import UserNotifications

/// Coordinates Firebase Cloud Messaging registration and APNs token forwarding.
/// Leaves `UNUserNotificationCenter.current().delegate` owned by `AmbientNotificationManager`.
final class PushNotificationManager: NSObject, MessagingDelegate, @unchecked Sendable {
    static let shared = PushNotificationManager()

    private static let tokenDefaultsKey = "jahon_fcm_token_v1"
    private static let optInDefaultsKey = "jahon_fcm_opt_in_v1"
    private static let quietStartDefaultsKey = "jahon_fcm_quiet_start_v1"
    private static let quietEndDefaultsKey = "jahon_fcm_quiet_end_v1"

    private override init() {
        super.init()
    }

    func configure() {
        guard Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil else {
            return
        }
        if FirebaseApp.app() == nil {
            FirebaseApp.configure()
        }
        Messaging.messaging().delegate = self
    }

    func handleAPNsDeviceToken(_ deviceToken: Data) {
        guard FirebaseApp.app() != nil else { return }
        Messaging.messaging().apnsToken = deviceToken
    }

    func syncPreferences(
        notificationsOptIn: Bool,
        quietStartHour: Int = 22,
        quietEndHour: Int = 8,
        defaults: UserDefaults = .standard
    ) {
        let clampedStart = max(0, min(23, quietStartHour))
        let clampedEnd = max(0, min(23, quietEndHour))
        defaults.set(notificationsOptIn, forKey: Self.optInDefaultsKey)
        defaults.set(clampedStart, forKey: Self.quietStartDefaultsKey)
        defaults.set(clampedEnd, forKey: Self.quietEndDefaultsKey)

        guard notificationsOptIn else { return }

        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }
            UIApplication.shared.registerForRemoteNotifications()
            guard FirebaseApp.app() != nil else { return }
            let quietStart = clampedStart
            let quietEnd = clampedEnd
            Messaging.messaging().token { [weak self] token, _ in
                guard let self, let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
                    return
                }
                Task { @MainActor in
                    UserDefaults.standard.set(token, forKey: Self.tokenDefaultsKey)
                    self.uploadToken(token, notificationsOptIn: true, quietStartHour: quietStart, quietEndHour: quietEnd)
                }
            }
        }
    }

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard let token = fcmToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            return
        }
        let defaults = UserDefaults.standard
        defaults.set(token, forKey: Self.tokenDefaultsKey)
        guard defaults.bool(forKey: Self.optInDefaultsKey) else { return }
        let quietStart = defaults.object(forKey: Self.quietStartDefaultsKey) as? Int ?? 22
        let quietEnd = defaults.object(forKey: Self.quietEndDefaultsKey) as? Int ?? 8
        uploadToken(token, notificationsOptIn: true, quietStartHour: quietStart, quietEndHour: quietEnd)
    }

    private func uploadToken(_ token: String, notificationsOptIn: Bool, quietStartHour: Int, quietEndHour: Int) {
        Task {
            _ = await SupabaseSyncClient.shared.upsertFcmToken(
                token: token,
                platform: "ios",
                quietStartHour: quietStartHour,
                quietEndHour: quietEndHour,
                notificationsOptIn: notificationsOptIn
            )
        }
    }
}
