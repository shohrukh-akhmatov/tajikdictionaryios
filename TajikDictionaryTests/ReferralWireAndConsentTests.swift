import XCTest
@testable import TajikDictionary

final class ReferralWireAndConsentTests: XCTestCase {
    func testDecodesExactWireFixtureResponsesAndRejectsInvalidPayloads() {
        let visitData = "{\"status\":\"no_reward\",\"reason\":\"visit_only_no_benefit\",\"bonusDays\":0}".data(using: .ascii)!
        XCTAssertEqual(ReferralWire.decode(operation: .recordLinkVisit, data: visitData), .noRewardVisit)

        let badVisit = "{\"status\":\"no_reward\",\"reason\":\"visit_only_no_benefit\",\"bonusDays\":7}".data(using: .ascii)!
        XCTAssertEqual(ReferralWire.decode(operation: .recordLinkVisit, data: badVisit), .unknown)

        let req = ReferralAttributeRequest(requestID: "fix-attr-1", inviterUID: "inv",
                                           inviterBindingEpoch: "ei", inviteeConsentConfirmed: true)
        XCTAssertNotNil(ReferralWire.encodeAttributeRequest(req))
        let badReq = ReferralAttributeRequest(requestID: "fix-attr-1", inviterUID: "inv",
                                              inviterBindingEpoch: "ei", termsVersion: "wrong-v1",
                                              inviteeConsentConfirmed: true)
        XCTAssertNil(ReferralWire.encodeAttributeRequest(badReq))

        let attrData = "{\"status\":\"pending\",\"attributionId\":\"ref-0000000000000001\",\"termsVersion\":\"referrals-7plus7-v1\",\"expiresAtMs\":1768471200000}".data(using: .ascii)!
        XCTAssertEqual(
            ReferralWire.decode(operation: .attributeReferral, data: attrData),
            .attribution(status: .pending, attributionID: "ref-0000000000000001",
                         termsVersion: ReferralWire.termsVersion, expiresAtMs: 1_768_471_200_000)
        )

        let missData = "{\"status\":\"unknown\"}".data(using: .ascii)!
        XCTAssertEqual(ReferralWire.decode(operation: .lookupAttribution, data: missData), .unknown)

        let statusData = "{\"status\":\"ok\",\"termsVersion\":\"referrals-7plus7-v1\",\"rewardedThisMonth\":0,\"monthlyLimit\":5,\"bonusDaysThisYear\":0,\"annualBonusDayLimit\":60,\"entries\":[{\"attributionId\":\"ref-0000000000000001\",\"role\":\"invitee\",\"status\":\"pending\",\"reason\":null,\"qualifiedCount\":0,\"requiredCount\":5,\"bonusDaysGranted\":0,\"updatedAtMs\":1767261600000}]}".data(using: .ascii)!
        XCTAssertEqual(
            ReferralWire.decode(operation: .getOwnerStatus, data: statusData),
            .ownerStatus(
                termsVersion: ReferralWire.termsVersion,
                rewardedThisMonth: 0,
                monthlyLimit: 5,
                bonusDaysThisYear: 0,
                annualBonusDayLimit: 60,
                entries: [
                    ReferralStatusEntry(
                        attributionID: "ref-0000000000000001", role: "invitee", status: .pending,
                        reason: nil, qualifiedCount: 0, requiredCount: 5, bonusDaysGranted: 0,
                        updatedAtMs: 1_767_261_600_000
                    )
                ]
            )
        )
    }

    func testConsentGateExcludesChildMissingProviderAndUndisclosedTerms() {
        XCTAssertTrue(ReferralConsentGate.canShareOrAccept(
            serviceAvailable: true, ownerRegistered: true, profileKind: .adult,
            termsShownBeforeAction: true, explicitConsentConfirmed: true,
            termsVersion: ReferralWire.termsVersion
        ))
        XCTAssertFalse(ReferralConsentGate.canShareOrAccept(
            serviceAvailable: false, ownerRegistered: true, profileKind: .adult,
            termsShownBeforeAction: true, explicitConsentConfirmed: true,
            termsVersion: ReferralWire.termsVersion
        ))
        XCTAssertFalse(ReferralConsentGate.canShareOrAccept(
            serviceAvailable: true, ownerRegistered: true, profileKind: .child,
            termsShownBeforeAction: true, explicitConsentConfirmed: true,
            termsVersion: ReferralWire.termsVersion
        ))
        XCTAssertFalse(ReferralConsentGate.canShareOrAccept(
            serviceAvailable: true, ownerRegistered: true, profileKind: .adult,
            termsShownBeforeAction: false, explicitConsentConfirmed: true,
            termsVersion: ReferralWire.termsVersion
        ))
        XCTAssertFalse(ReferralConsentGate.canShareOrAccept(
            serviceAvailable: true, ownerRegistered: true, profileKind: .adult,
            termsShownBeforeAction: true, explicitConsentConfirmed: false,
            termsVersion: ReferralWire.termsVersion
        ))
    }
}
