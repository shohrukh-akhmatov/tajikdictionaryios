import Foundation
import XCTest
@testable import TajikDictionary

final class IntroReminderPermissionGateTests: XCTestCase {
    @MainActor
    private func completion() -> IntroReminderPermissionGate.Completion {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(NSObject()),
            profileID: "default", createdAtMs: 0, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(NSObject()), containerID: ObjectIdentifier(NSObject()))
        return .init(id: UUID(), owner: owner, preferenceRevision: UUID(), language: .english)
    }

    @MainActor
    func testCoverCompletionBeforeDismissalCannotBorrowRootVisit() throws {
        var gate = IntroReminderPermissionGate()
        let original = completion(), stale = completion()
        gate.arm(original)
        gate.arm(stale)
        XCTAssertTrue(gate.awaitingOwnCoverReturn)
        XCTAssertEqual(gate.completion, original)
        XCTAssertNil(gate.receipt)
        XCTAssertNil(gate.bind(original, visit: UUID(), foreground: true))
        XCTAssertFalse(gate.dismiss(stale))
        XCTAssertTrue(gate.dismiss(original))
        XCTAssertTrue(gate.awaitingOwnCoverReturn)
        XCTAssertNil(gate.bind(original, visit: nil, foreground: true))
        XCTAssertNil(gate.bind(original, visit: UUID(), foreground: false))
        let remounted = UUID()
        let receipt = try XCTUnwrap(gate.bind(original, visit: remounted, foreground: true))
        XCTAssertEqual(receipt.scope.visit, remounted)
        XCTAssertEqual(receipt.scope.owner, original.owner)
        XCTAssertFalse(gate.awaitingOwnCoverReturn)
        XCTAssertNil(gate.bind(original, visit: UUID(), foreground: true))
        XCTAssertFalse(gate.dismiss(original))
        XCTAssertFalse(gate.transition(receipt, from: .waiting, to: .granted))
        XCTAssertFalse(gate.survivesTransientInactive)
        XCTAssertTrue(gate.transition(receipt, from: .waiting, to: .checking))
        XCTAssertFalse(gate.survivesTransientInactive)
        XCTAssertTrue(gate.transition(receipt, from: .checking, to: .prompting))
        XCTAssertTrue(gate.survivesTransientInactive)
        XCTAssertTrue(gate.transition(receipt, from: .prompting, to: .granted))
        XCTAssertTrue(gate.survivesTransientInactive)
        gate.retire()
        XCTAssertNil(gate.receipt)
        XCTAssertFalse(gate.transition(receipt, from: .prompting, to: .granted))
        gate.arm(original)
        XCTAssertNil(gate.completion)
    }

    @MainActor
    func testRetiredCoverOrDelayCannotBorrowReplacementRoot() throws {
        var beforeDismissal = IntroReminderPermissionGate()
        let original = completion()
        beforeDismissal.arm(original)
        beforeDismissal.retire()
        XCTAssertFalse(beforeDismissal.dismiss(original))
        XCTAssertNil(beforeDismissal.bind(original, visit: UUID(), foreground: true))
        beforeDismissal.arm(completion())
        XCTAssertNil(beforeDismissal.completion)

        var gate = IntroReminderPermissionGate()
        gate.arm(original)
        XCTAssertTrue(gate.dismiss(original))
        let receipt = try XCTUnwrap(gate.bind(original, visit: UUID(), foreground: true))
        gate.retire()
        XCTAssertFalse(gate.transition(receipt, from: .waiting, to: .checking))
        XCTAssertNil(gate.bind(original, visit: UUID(), foreground: true))
        gate.arm(completion())
        XCTAssertNil(gate.completion)
    }

    @MainActor
    func testExplicitAndCorruptLocalReminderChoicesNeverEligibleForIntro() throws {
        let suite = "IntroReminderFixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let language = AppLanguage.current
        defer {
            defaults.removePersistentDomain(forName: suite)
            AppLanguage.current = language
        }
        let pristine = PreOpenStorageInventory(classification: .pristine, scannedAt: Date(timeIntervalSince1970: 1),
            appSupportPath: nil, documentsPath: nil, backupPaths: [], legacyStores: [],
            sidecars: [], orphanSidecars: [], opaqueLegacyBackupFiles: [], qualifiedBackupFiles: [],
            freshRegistrationMarkers: [], ambiguousEntries: [], unreadablePaths: [])
        let settings = SettingsStore(defaults: defaults, preOpenInventory: pristine)
        XCTAssertTrue(settings.mayOfferIntroReminderPermission)
        defaults.set("legacy-invalid", forKey: "notifications_enabled_v2")
        XCTAssertFalse(settings.mayOfferIntroReminderPermission)
        defaults.set(true, forKey: "notifications_enabled_v2")
        XCTAssertFalse(settings.mayOfferIntroReminderPermission)
        defaults.set(false, forKey: "notifications_enabled_v2")
        XCTAssertFalse(settings.mayOfferIntroReminderPermission)
        defaults.removeObject(forKey: "notifications_enabled_v2")
        XCTAssertTrue(settings.mayOfferIntroReminderPermission)
        settings.disableReminderExplicitly()
        XCTAssertFalse(settings.mayOfferIntroReminderPermission)
        defaults.removeObject(forKey: "notifications_enabled_v2")
        XCTAssertFalse(settings.mayOfferIntroReminderPermission)
    }
}
