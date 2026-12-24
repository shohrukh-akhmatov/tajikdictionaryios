import Foundation

/// Remote push transport is intentionally held until the server and iOS have a
/// trusted, current adult/installation binding, explicit remote consent and a
/// verifiable registration/revocation contract. Local reminders remain owned
/// and scheduled by AmbientNotificationManager independently of these hooks.
/// Do not initialize Firebase Messaging, register APNs, persist tokens, or
/// transmit tokens from this compatibility facade.
final class PushNotificationManager: NSObject, @unchecked Sendable {
    static let shared = PushNotificationManager()

    private override init() {
        super.init()
    }

    func configure() {
        // No trusted remote provider is bound.
    }

    func handleAPNsDeviceToken(_ deviceToken: Data) {
        // Discard legacy or unsolicited callbacks without retaining the token.
    }

    func syncPreferences(
        notificationsOptIn: Bool,
        quietStartHour: Int = 22,
        quietEndHour: Int = 8,
        defaults: UserDefaults = .standard
    ) {
        // Local reminder preferences are handled independently by the caller.
        // They are not remote push consent and may not start registration.
    }
}
