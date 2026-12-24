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
