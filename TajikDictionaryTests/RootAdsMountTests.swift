import Foundation
import Observation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class RootAdsMountTests: XCTestCase {
    private func owner(_ settings: NSObject, _ context: NSObject, _ container: NSObject,
                       profileID: String = "adult", createdAtMs: Int64 = 1,
                       kind: ProfileKind = .adult, activation: UUID) -> WordGameMountedOwner {
        WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profileID,
                             createdAtMs: createdAtMs, kind: kind, activation: activation,
                             contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
    }

    func testForegroundLossDoesNotReplaceMountedOwnerAndStaleIdentityIsDenied() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let activation = UUID()
        let current = owner(settings, context, container, activation: activation)
        let gate = RootAdsMount()
        gate.owner = current
        XCTAssertFalse(gate.owns(current, observed: current))
        gate.visible = true
        gate.presentationReady = true
        XCTAssertTrue(gate.owns(current, observed: current))
        XCTAssertTrue(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1))
        XCTAssertFalse(gate.permitsPresentation(liveReady: false, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1)) // modal changed before root observation
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 2,
            foregroundScene: true, keyWindowCount: 1)) // a background second root must not borrow active window
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: false, keyWindowCount: 1))
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 0))
        gate.presentationReady = false
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1))
        XCTAssertTrue(gate.owns(current, observed: current)) // SDK modal loss of focus is not identity
        XCTAssertFalse(gate.owns(current, observed: nil))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, context, container, activation: UUID())))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, context, container, createdAtMs: 2, activation: activation)))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, NSObject(), container, activation: activation)))
        let child = owner(settings, context, container, kind: .child, activation: activation)
        gate.owner = child
        XCTAssertFalse(gate.owns(child, observed: child))
        gate.release()
        XCTAssertNil(gate.owner)
        XCTAssertFalse(gate.presentationReady)
    }

    func testAutomaticStartupRequiresCurrentDictionaryBrowseReceipt() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let current = owner(settings, context, container, activation: UUID())
        let gate = RootAdsMount()
        gate.owner = current
        gate.visible = true
        gate.presentationReady = true
        XCTAssertFalse(gate.permitsBrowseStartup(expected: current, rootBrowseReady: true))

        let firstVisit = UUID()
        var pageCurrent = true
        gate.applyBrowseEvent(.mounted(.init(visit: firstVisit, owner: current,
                                            isCurrent: { pageCurrent }, isIntroIdle: { pageCurrent })))
        XCTAssertTrue(gate.permitsBrowseStartup(expected: current, rootBrowseReady: true))
        XCTAssertFalse(gate.permitsBrowseStartup(expected: current, rootBrowseReady: false))
        pageCurrent = false // Child route changed before the root observer ran.
        XCTAssertFalse(gate.permitsBrowseStartup(expected: current, rootBrowseReady: true))
        XCTAssertTrue(gate.applyBrowseEvent(.changed(firstVisit)))
        let replacement = UUID()
        let otherOwner = owner(settings, context, container, activation: UUID())
        gate.applyBrowseEvent(.mounted(.init(visit: replacement, owner: otherOwner,
                                            isCurrent: { true }, isIntroIdle: { true })))
        XCTAssertFalse(gate.applyBrowseEvent(.retired(firstVisit)))
        XCTAssertFalse(gate.permitsBrowseStartup(expected: current, rootBrowseReady: true))
        gate.owner = otherOwner
        XCTAssertTrue(gate.permitsBrowseStartup(expected: otherOwner, rootBrowseReady: true))
        XCTAssertTrue(gate.applyBrowseEvent(.retired(replacement)))
        XCTAssertFalse(gate.permitsBrowseStartup(expected: otherOwner, rootBrowseReady: true))
        // A Settings privacy request still uses foreground presentation,
        // which is not made dependent on the Dictionary browse receipt.
        XCTAssertTrue(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1))
    }

    func testIntroReminderUsesIdleVisitWithoutAdStartupOrRepositoryReadiness() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let current = owner(settings, context, container, activation: UUID())
        let gate = RootAdsMount()
        gate.visible = true
        let visit = UUID()
        var idle = true
        gate.applyBrowseEvent(.mounted(.init(visit: visit, owner: current,
                                            isCurrent: { false }, isIntroIdle: { idle })))
        XCTAssertNil(gate.owner) // No ad authority is bound.
        XCTAssertFalse(gate.permitsBrowseStartup(expected: current, rootBrowseReady: true))
        XCTAssertEqual(gate.introBrowseVisit(expected: current), visit)
        XCTAssertTrue(gate.permitsIntroReminder(expected: current, visit: visit, rootReady: true))
        XCTAssertFalse(gate.permitsIntroReminder(expected: current, visit: UUID(), rootReady: true))
        let other = owner(settings, context, container, activation: UUID())
        XCTAssertFalse(gate.permitsIntroReminder(expected: other, visit: visit, rootReady: true))
        XCTAssertFalse(gate.permitsIntroReminder(expected: current, visit: visit, rootReady: false))
        idle = false
        XCTAssertFalse(gate.permitsIntroReminder(expected: current, visit: visit, rootReady: true))
        idle = true
        XCTAssertTrue(gate.applyBrowseEvent(.retired(visit)))
        XCTAssertFalse(gate.permitsIntroReminder(expected: current, visit: visit, rootReady: true))
    }

    func testFreshDefaultRegistryAdmitsExactAdultButRootStillRejectsUnregisteredStore() throws {
        let suite = "RootAdsFreshDefault-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }

        let settings = SettingsStore(defaults: defaults)
        let activeID = settings.activeProfileId
        XCTAssertNil(defaults.object(forKey: "profiles_json_v1"))
        XCTAssertNil(defaults.object(forKey: "active_profile_id"))
        XCTAssertTrue(settings.hasUntouchedDefaultAdultProfileRegistry())

        // Unregistered in-memory store must still fail closed.
        let schema = Schema([FavoriteItem.self])
        let unregistered = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let unregisteredContext = ModelContext(unregistered)
        let unregisteredOrigin = SavedWordProfileOrigin(
            profileID: activeID,
            activation: settings.savedWordActivation,
            containerID: ObjectIdentifier(unregistered)
        )
        XCTAssertNil(RootView.captureRootAdsOwner(settings: settings, context: unregisteredContext, origin: unregisteredOrigin))

        // Registry classification is separate from mounted-store admission.
        // Construct a synthetic identity for that narrow helper; never open the
        // default persistent SwiftData store, even with an isolated defaults suite.
        let admitted = WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: activeID, createdAtMs: 0, kind: .adult,
            activation: settings.savedWordActivation, contextID: ObjectIdentifier(unregisteredContext),
            containerID: ObjectIdentifier(unregistered))
        XCTAssertEqual(admitted.profileID, LearnerProfile.defaultProfileId)
        XCTAssertEqual(admitted.kind, .adult)
        XCTAssertTrue(settings.admitsMountedProfileAuthority(admitted, adultOnly: true))
        XCTAssertNotNil(settings.backupRegistryRowsIfAdmitted(admitted))
        XCTAssertNil(settings.registeredModelContainerID(for: activeID))
        XCTAssertNil(RootView.captureRootAdsOwner(settings: settings, context: unregisteredContext,
                                                origin: unregisteredOrigin))

        // Wrong-typed / corrupted registry key must fail closed.
        defaults.set("bad", forKey: "profiles_json_v1")
        XCTAssertFalse(settings.admitsMountedProfileAuthority(admitted, adultOnly: true))
        XCTAssertNil(RootView.captureRootAdsOwner(settings: settings, context: unregisteredContext, origin: unregisteredOrigin))
        XCTAssertNil(settings.backupRegistryRowsIfAdmitted(admitted))
    }

    func testRootAdsMountVisibilityChangesAreObservable() {
        let gate = RootAdsMount()
        let visibleChanged = expectation(description: "visible changed")
        withObservationTracking {
            _ = gate.visible
        } onChange: {
            visibleChanged.fulfill()
        }
        gate.visible = true
        wait(for: [visibleChanged], timeout: 1.0)
        XCTAssertFalse(gate.presentationReady)

        let readyChanged = expectation(description: "presentationReady changed")
        withObservationTracking {
            _ = gate.presentationReady
        } onChange: {
            readyChanged.fulfill()
        }
        gate.presentationReady = true
        wait(for: [readyChanged], timeout: 1.0)
    }
}
