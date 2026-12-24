import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class YouMountedReceiptTests: XCTestCase {
    func testAdultAndChildLocalReceiptsRequireExactMountedOwnerVisitAndSession() {
        let settingsToken = NSObject()
        let contextToken = NSObject()
        let storeToken = NSObject()
        let replacement = NSObject()
        let activation = UUID()
        let session = UUID()
        let mount = UUID()
        func origin(kind: ProfileKind = .adult, profileID: String = "a", incarnation: Int64 = 1,
                    settingsID: ObjectIdentifier? = nil, contextID: ObjectIdentifier? = nil,
                    containerID: ObjectIdentifier? = nil, activationID: UUID? = nil,
                    sessionID: UUID? = nil, mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: settingsID ?? ObjectIdentifier(settingsToken), profileID: profileID,
                               createdAtMs: incarnation, kind: kind, activation: activationID ?? activation,
                               contextID: contextID ?? ObjectIdentifier(contextToken),
                               containerID: containerID ?? ObjectIdentifier(storeToken)),
                  practiceSessionID: sessionID ?? session, mode: mode)
        }

        let current = origin()
        let receipt = YouMountedActionReceipt(origin: current, mount: mount)
        XCTAssertTrue(receipt.matches(observedOwner: current, currentMount: mount))
        XCTAssertFalse(receipt.matches(observedOwner: nil, currentMount: mount))
        XCTAssertFalse(receipt.matches(observedOwner: current, currentMount: nil))
        XCTAssertFalse(receipt.matches(observedOwner: current, currentMount: UUID()))
        for changed in [
            origin(kind: .child), origin(profileID: "b"), origin(incarnation: 2),
            origin(settingsID: ObjectIdentifier(replacement)), origin(contextID: ObjectIdentifier(replacement)),
            origin(containerID: ObjectIdentifier(replacement)), origin(activationID: UUID()),
            origin(sessionID: UUID()), origin(mode: .tjRu)
        ] {
            XCTAssertFalse(receipt.matches(observedOwner: changed, currentMount: mount))
        }
        let child = origin(kind: .child)
        let childReceipt = YouMountedActionReceipt(origin: child, mount: mount)
        XCTAssertTrue(childReceipt.matches(observedOwner: child, currentMount: mount))
        XCTAssertFalse(childReceipt.matches(observedOwner: current, currentMount: mount))

        let composed = origin(profileID: "caf\u{00e9}")
        let decomposed = origin(profileID: "cafe\u{0301}")
        XCTAssertEqual(composed, decomposed)
        let raw = YouMountedActionReceipt(origin: composed, mount: mount)
        XCTAssertNotEqual(raw, YouMountedActionReceipt(origin: decomposed, mount: mount))
        XCTAssertFalse(raw.matches(observedOwner: decomposed, currentMount: mount))
    }

    func testCancelledOrReplacedChildGateCannotApproveAnotherActionOrLearner() {
        let token = NSObject()
        let mount = UUID()
        func origin(kind: ProfileKind, activation: UUID = UUID()) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: ObjectIdentifier(token), profileID: "child",
                               createdAtMs: 1, kind: kind, activation: activation,
                               contextID: ObjectIdentifier(token), containerID: ObjectIdentifier(token)),
                  practiceSessionID: UUID(), mode: .tjEn)
        }
        let current = YouMountedActionReceipt(origin: origin(kind: .child), mount: mount)
        let first = YouPendingParentAction(receipt: current, action: .settings)
        let replacement = YouPendingParentAction(receipt: current, action: .plans)
        let sameActionReplacement = YouPendingParentAction(receipt: current, action: .settings)
        XCTAssertTrue(first.canApprove(presented: first, current: current))
        XCTAssertFalse(first.canApprove(presented: replacement, current: current))
        XCTAssertFalse(first.canApprove(presented: sameActionReplacement, current: current))
        XCTAssertFalse(first.canApprove(presented: nil, current: current))
        XCTAssertFalse(first.canComplete(current: nil))
        XCTAssertFalse(first.canComplete(current: YouMountedActionReceipt(origin: current.origin, mount: UUID())))
        XCTAssertFalse(first.canComplete(current: YouMountedActionReceipt(origin: origin(kind: .child), mount: mount)))
        let adult = YouMountedActionReceipt(origin: origin(kind: .adult), mount: mount)
        let wrongRole = YouPendingParentAction(receipt: adult, action: .settings)
        XCTAssertFalse(wrongRole.canApprove(presented: wrongRole, current: adult))
    }

    func testBackupCredentialNeedsExactRawRegisteredAdultNotFallback() throws {
        let settingsToken = NSObject()
        let contextToken = NSObject()
        let containerToken = NSObject()
        let otherToken = NSObject()
        let activation = UUID()
        let profile = LearnerProfile(id: "fixture-A", name: "Fixture", avatar: "x",
                                     colorHex: "#000000", kind: .adult, createdAtMs: 42)
        let raw = try JSONEncoder().encode([profile])
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settingsToken),
            profileID: profile.id, createdAtMs: profile.createdAtMs, kind: .adult,
            activation: activation, contextID: ObjectIdentifier(contextToken),
            containerID: ObjectIdentifier(containerToken))
        func observation(_ data: Data?, active: String? = "fixture-A",
                         observed: [LearnerProfile]? = nil,
                         settingsID: ObjectIdentifier? = nil,
                         activationID: UUID? = nil) -> QualifiedStoreRegistrationObservation {
            .init(settingsID: settingsID ?? ObjectIdentifier(settingsToken),
                  rawProfiles: data, rawActiveID: active, observedProfiles: observed ?? [profile],
                  observedActiveID: "fixture-A", activation: activationID ?? activation,
                  applicationSupportRoot: nil, cached: [])
        }
        XCTAssertTrue(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(raw)))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(nil)))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(raw, active: nil)))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(raw, active: "fixture-B")))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(
            raw, settingsID: ObjectIdentifier(otherToken))))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(raw, activationID: UUID())))
        let child = LearnerProfile(id: profile.id, name: "Fixture", avatar: "x",
                                   colorHex: "#000000", kind: .child, createdAtMs: 42)
        let newer = LearnerProfile(id: profile.id, name: "Fixture", avatar: "x",
                                   colorHex: "#000000", kind: .adult, createdAtMs: 43)
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(
            try JSONEncoder().encode([child]), observed: [child])))
        XCTAssertFalse(YouBackupAdultReceipt.registeredAdult(owner: owner, observation: observation(
            try JSONEncoder().encode([newer]), observed: [newer])))
    }

    func testHeldMetricsCanOnlyDisableExistingCurrentAdultPreference() {
        let token = NSObject()
        let activation = UUID()
        let session = UUID()
        let mount = UUID()
        func receipt(_ kind: ProfileKind, mountID: UUID? = nil) -> YouMountedActionReceipt {
            let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(token),
                profileID: "fixture", createdAtMs: 1, kind: kind, activation: activation,
                contextID: ObjectIdentifier(token), containerID: ObjectIdentifier(token))
            return .init(origin: .init(owner: owner, practiceSessionID: session, mode: .tjEn), mount: mountID ?? mount)
        }
        let adult = receipt(.adult)
        XCTAssertTrue(YouLocalMetricsPreference.canDisable(expected: adult, current: adult,
            currentlyEnabled: true, requested: false))
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: adult, current: adult,
            currentlyEnabled: false, requested: true))
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: adult, current: adult,
            currentlyEnabled: true, requested: true))
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: adult, current: adult,
            currentlyEnabled: false, requested: false))
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: adult, current: nil,
            currentlyEnabled: true, requested: false))
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: adult, current: receipt(.adult, mountID: UUID()),
            currentlyEnabled: true, requested: false))
        let child = receipt(.child)
        XCTAssertFalse(YouLocalMetricsPreference.canDisable(expected: child, current: child,
            currentlyEnabled: true, requested: false))
    }

    func testCaptureWithoutFirstMountedOwnerNeverOpensAnotherStore() throws {
        let suite = "YouMount-\(UUID().uuidString)"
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
        let initialStore = settings.registeredModelContainerID(for: settings.activeProfileId)
        XCTAssertNil(YouMountedActionReceipt.capture(settings: settings, context: context,
                                                      mountedOrigin: nil, expectedOwner: nil, mount: UUID()))
        XCTAssertEqual(settings.registeredModelContainerID(for: settings.activeProfileId), initialStore)
    }
}
