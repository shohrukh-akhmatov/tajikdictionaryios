import Foundation
import XCTest
@testable import TajikDictionary

final class StudyClassicMountAdmissionTests: XCTestCase {
    private let identities = (0..<3).map { _ in NSObject() }

    private func owner(_ profileID: String) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(identities[0]), profileID: profileID,
              createdAtMs: 1, kind: .adult, activation: UUID(),
              contextID: ObjectIdentifier(identities[1]), containerID: ObjectIdentifier(identities[2]))
    }

    func testRegistryAuthorityAndExactMountedAndActiveBytesAreRequired() {
        let exact = owner("cafe\u{301}")
        XCTAssertTrue(StudyClassicMountAdmission.admits(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "cafe\u{301}", registryAdmitted: true))
        XCTAssertFalse(StudyClassicMountAdmission.admits(exact, mountedProfileID: "café",
            activeProfileID: "cafe\u{301}", registryAdmitted: true))
        XCTAssertFalse(StudyClassicMountAdmission.admits(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "café", registryAdmitted: true))
        XCTAssertFalse(StudyClassicMountAdmission.admits(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "cafe\u{301}", registryAdmitted: false))
        XCTAssertFalse(StudyClassicMountAdmission.admits(exact, mountedProfileID: "another",
            activeProfileID: "another", registryAdmitted: true))
    }
}
