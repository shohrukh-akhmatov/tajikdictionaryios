import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class ShareCardOwnerAuthorityTests: XCTestCase {
    private func owner(_ settings: NSObject, _ context: NSObject, _ container: NSObject,
                       profileID: String = "adult", createdAtMs: Int64 = 1,
                       kind: ProfileKind = .adult, activation: UUID, session: UUID) -> WordGameLaunchOrigin {
        WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: profileID, createdAtMs: createdAtMs, kind: kind,
            activation: activation, contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container)), practiceSessionID: session, mode: .tjEn)
    }

    @MainActor
    func testUntouchedDefaultAdultRegistryRequiresActualAbsentRawObjects() throws {
        let suite = "ShareCardFreshDefault-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let profilesKey = "profiles_json_v1"
        let activeKey = "active_profile_id"
        XCTAssertNil(defaults.object(forKey: profilesKey))
        XCTAssertNil(defaults.object(forKey: activeKey))
        XCTAssertTrue(settings.hasUntouchedDefaultAdultProfileRegistry())

        // Wrong-typed raw values cast to nil in the older observation. They
        // are present, not fresh, and must not be repaired or removed.
        defaults.set("not registry data", forKey: profilesKey)
        XCTAssertNil(settings.qualifiedStoreRegistrationObservation().rawProfiles)
        XCTAssertFalse(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertEqual(defaults.object(forKey: profilesKey) as? String, "not registry data")
        defaults.removeObject(forKey: profilesKey)

        defaults.set(123, forKey: activeKey)
        XCTAssertNil(settings.qualifiedStoreRegistrationObservation().rawActiveID)
        XCTAssertFalse(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertEqual(defaults.object(forKey: activeKey) as? Int, 123)
        defaults.removeObject(forKey: activeKey)

        let malformed = Data("not JSON".utf8)
        defaults.set(malformed, forKey: profilesKey)
        XCTAssertFalse(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertEqual(defaults.data(forKey: profilesKey), malformed)
        defaults.removeObject(forKey: profilesKey)

        // Even an otherwise valid single default key is not untouched.
        defaults.set(LearnerProfile.defaultProfileId, forKey: activeKey)
        XCTAssertFalse(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertEqual(defaults.string(forKey: activeKey), LearnerProfile.defaultProfileId)
        defaults.removeObject(forKey: activeKey)
        XCTAssertTrue(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertNil(defaults.object(forKey: profilesKey))
        XCTAssertNil(defaults.object(forKey: activeKey))
    }

    @MainActor
    func testUntouchedDefaultRegistryDoesNotAuthorizeAnUnregisteredMountedStore() throws {
        let suite = "ShareCardUnregistered-\(UUID().uuidString)"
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
        let mounted = SavedWordProfileOrigin(profileID: id, activation: settings.savedWordActivation,
                                               containerID: ObjectIdentifier(container))
        XCTAssertTrue(settings.hasUntouchedDefaultAdultProfileRegistry())
        XCTAssertNil(ShareCardOwnerAuthority.capture(settings: settings, context: context, mountedOrigin: mounted))
        XCTAssertNil(ShareCardOwnerAuthority.capture(settings: settings, context: context, mountedOrigin: nil))
        XCTAssertNil(settings.registeredModelContainerID(for: id))
        XCTAssertNil(defaults.object(forKey: "profiles_json_v1"))
        XCTAssertNil(defaults.object(forKey: "active_profile_id"))
    }

    func testUnknownChildAndHiddenShareFailClosed() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let activation = UUID(), session = UUID()
        let adult = owner(settings, context, container, activation: activation, session: session)
        let child = owner(settings, context, container, kind: .child, activation: activation, session: session)
        XCTAssertTrue(ShareCardOwnerAuthority.allows(expected: adult, observed: adult, visible: true))
        XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: nil, observed: adult, visible: true))
        XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: adult, observed: nil, visible: true))
        XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: child, observed: child, visible: true))
        XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: adult, observed: child, visible: true))
        XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: adult, observed: adult, visible: false))
    }

    func testAwayBackAndSameIDReplacementRetirePriorShare() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let activation = UUID(), session = UUID()
        let initial = owner(settings, context, container, activation: activation, session: session)
        let away = owner(settings, context, container, profileID: "other",
                         activation: UUID(), session: session)
        let back = owner(settings, context, container, activation: UUID(), session: session)
        let replaced = owner(settings, context, container, createdAtMs: 7,
                             activation: activation, session: session)
        let otherSession = owner(settings, context, container, activation: activation, session: UUID())
        for changed in [away, back, replaced, otherSession] {
            XCTAssertFalse(ShareCardOwnerAuthority.allows(expected: initial, observed: changed, visible: true))
        }
        XCTAssertTrue(ShareCardOwnerAuthority.allows(expected: back, observed: back, visible: true))
    }
}
