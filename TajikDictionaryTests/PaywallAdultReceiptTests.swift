import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class PaywallAdultReceiptTests: XCTestCase {
    func testExactAdultMountOnlyAndAllStaleOwnerChangesDenied() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let otherSettings = NSObject()
        let otherContext = NSObject()
        let otherContainer = NSObject()
        let activation = UUID()
        func owner(kind: ProfileKind = .adult, profileID: String = "adult", incarnation: Int64 = 1,
                   settingsID: ObjectIdentifier? = nil, contextID: ObjectIdentifier? = nil,
                   containerID: ObjectIdentifier? = nil, activationID: UUID? = nil) -> WordGameMountedOwner {
            .init(settingsID: settingsID ?? ObjectIdentifier(settings), profileID: profileID,
                  createdAtMs: incarnation, kind: kind, activation: activationID ?? activation,
                  contextID: contextID ?? ObjectIdentifier(context),
                  containerID: containerID ?? ObjectIdentifier(container))
        }
        let original = owner()
        let receipt = PaywallAdultReceipt(id: UUID(), owner: original)
        XCTAssertTrue(receipt.matches(observedOwner: original, activeReceipt: receipt))
        XCTAssertFalse(receipt.matches(observedOwner: nil, activeReceipt: receipt))
        XCTAssertFalse(receipt.matches(observedOwner: original, activeReceipt: nil))
        let reopened = PaywallAdultReceipt(id: UUID(), owner: original)
        XCTAssertFalse(receipt.matches(observedOwner: original, activeReceipt: reopened))
        for changed in [
            owner(kind: .child), owner(profileID: "other"), owner(incarnation: 2),
            owner(settingsID: ObjectIdentifier(otherSettings)), owner(contextID: ObjectIdentifier(otherContext)),
            owner(containerID: ObjectIdentifier(otherContainer)), owner(activationID: UUID())
        ] {
            XCTAssertFalse(receipt.matches(observedOwner: changed, activeReceipt: receipt))
        }
        let child = owner(kind: .child)
        let childReceipt = PaywallAdultReceipt(id: UUID(), owner: child)
        XCTAssertFalse(childReceipt.matches(observedOwner: child, activeReceipt: childReceipt))
    }

    func testActualCaptureDoesNotOpenUnregisteredStoreOrUseFallback() throws {
        let suite = "PaywallAdult-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let id = settings.activeProfileId
        let origin = SavedWordProfileOrigin(profileID: id, activation: settings.savedWordActivation,
                                           containerID: ObjectIdentifier(container))
        XCTAssertNil(settings.registeredModelContainerID(for: id))
        XCTAssertNil(PaywallAdultReceipt.capture(settings: settings, context: context, mountedOrigin: origin, mountID: UUID()))
        XCTAssertNil(PaywallAdultReceipt.capture(settings: settings, context: context, mountedOrigin: nil, mountID: UUID()))
        XCTAssertNil(settings.registeredModelContainerID(for: id))
    }

    func testRestoreStatusRequiresSuccessfulStoreSyncEvenWithExistingEntitlement() {
        for plan in [StudyPlan.free, .adFree, .plus, .pro] {
            for removed in [false, true] {
                XCTAssertEqual(PaywallRestoreStatus.message(syncSucceeded: false, plan: plan, adsRemoved: removed),
                               AppLanguage.localized("Purchases could not be restored. Please try again."))
            }
        }
        XCTAssertEqual(PaywallRestoreStatus.message(syncSucceeded: true, plan: .free, adsRemoved: false),
                       AppLanguage.localized("No active purchases could be verified."))
        XCTAssertEqual(PaywallRestoreStatus.message(syncSucceeded: true, plan: .plus, adsRemoved: false),
                       AppLanguage.localized("Purchases restored."))
        XCTAssertEqual(PaywallRestoreStatus.message(syncSucceeded: true, plan: .free, adsRemoved: true),
                       AppLanguage.localized("Purchases restored."))
    }

    func testTrialBookkeepingWithoutUnsafeNotificationForAlreadyVerifiedOperation() async throws {
        let suite = "PaywallTrial-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(7 * 86_400)
        let recorded = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .monthly, settings: settings, trialEnd: expiry, now: now, scheduleNotification: false
        )
        XCTAssertTrue(recorded)
        XCTAssertEqual(settings.trialStartEpoch, now.timeIntervalSince1970)
        let duplicate = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .monthly, settings: settings, trialEnd: expiry, now: now.addingTimeInterval(60), scheduleNotification: false
        )
        XCTAssertFalse(duplicate)
        XCTAssertEqual(settings.trialStartEpoch, now.timeIntervalSince1970)
    }
}
