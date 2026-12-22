import XCTest
@testable import TajikDictionary

final class CloudRestoreConsentGateTests: XCTestCase {
    func testCloudRestoreRequiresPlusOrProAdultConsentSameOwnerAndFreshReadback() {
        for plan in [StudyPlan.plus, .pro] {
            XCTAssertTrue(CloudRestoreAdmission.canRestoreFromCloud(
                plan: plan, profileKind: .adult,
                explicitConsentConfirmed: true, sameOwnerVerified: true, freshReadbackVerified: true
            ))
        }
        for plan in [StudyPlan.free, .adFree] {
            XCTAssertFalse(CloudRestoreAdmission.canRestoreFromCloud(
                plan: plan, profileKind: .adult,
                explicitConsentConfirmed: true, sameOwnerVerified: true, freshReadbackVerified: true
            ))
        }
        XCTAssertFalse(CloudRestoreAdmission.canRestoreFromCloud(
            plan: .plus, profileKind: .child,
            explicitConsentConfirmed: true, sameOwnerVerified: true, freshReadbackVerified: true
        ))
        XCTAssertFalse(CloudRestoreAdmission.canRestoreFromCloud(
            plan: .plus, profileKind: .adult,
            explicitConsentConfirmed: false, sameOwnerVerified: true, freshReadbackVerified: true
        ))
        XCTAssertFalse(CloudRestoreAdmission.canRestoreFromCloud(
            plan: .plus, profileKind: .adult,
            explicitConsentConfirmed: true, sameOwnerVerified: false, freshReadbackVerified: true
        ))
        XCTAssertFalse(CloudRestoreAdmission.canRestoreFromCloud(
            plan: .plus, profileKind: .adult,
            explicitConsentConfirmed: true, sameOwnerVerified: true, freshReadbackVerified: false
        ))
    }

    func testLocalExportAndEssentialLearningRemainFreeAndAccountless() {
        XCTAssertTrue(CloudRestoreAdmission.isLocalExportFreeAndAccountless(isSignedIn: false))
        XCTAssertTrue(CloudRestoreAdmission.isEssentialLearningFreeWithoutAdsOrPlus(isSignedIn: false))
    }
}
