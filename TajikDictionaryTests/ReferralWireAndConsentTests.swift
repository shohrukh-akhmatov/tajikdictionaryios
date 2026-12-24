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

    func testRetiredConsentGateDeniesEvenPreviouslyEligibleAdult() {
        XCTAssertFalse(ReferralConsentGate.canShareOrAccept(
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

    @MainActor
    func testRetiredServiceCannotUseInjectedLegacyTransport() async {
        let port = CountingReferralPort()
        let service = ReferralWireService(port: port)
        for operation in [ReferralOperation.recordLinkVisit, .attributeReferral, .lookupAttribution, .getOwnerStatus] {
            let reply = await service.invoke(operation, body: Data("{}".utf8))
            XCTAssertEqual(reply, .unavailable)
        }
        XCTAssertEqual(port.calls, 0)
    }

    func testInvalidNumbersAndContradictoryGrantsCannotBecomeBenefits() throws {
        let request = ReferralAttributeRequest(requestID: "one", inviterUID: "adult",
            inviterBindingEpoch: "first", inviteeConsentConfirmed: false)
        XCTAssertNil(ReferralWire.encodeAttributeRequest(request))
        for invalid in ["false", "0.5", "-0.5", "null"] {
            let raw = #"{"status":"no_reward","reason":"visit_only_no_benefit","bonusDays":\#(invalid)}"#
            XCTAssertEqual(ReferralWire.decode(operation: .recordLinkVisit, data: Data(raw.utf8)), .unknown)
        }
        let entry: [String: Any] = [
            "status": "granted", "attributionId": "one", "role": "inviter", "qualifiedCount": 5,
            "requiredCount": 5, "bonusDaysGranted": 7, "updatedAtMs": 1_767_261_600_000
        ]
        func status(_ entries: [[String: Any]], monthly: Int = 1) throws -> ReferralReply {
            let data = try JSONSerialization.data(withJSONObject: [
                "status": "ok", "termsVersion": ReferralWire.termsVersion, "entries": entries,
                "rewardedThisMonth": monthly, "monthlyLimit": 5, "bonusDaysThisYear": 7, "annualBonusDayLimit": 60
            ] as [String: Any])
            return ReferralWire.decode(operation: .getOwnerStatus, data: data)
        }
        guard case .ownerStatus = try status([entry]) else { return XCTFail("Valid grant was rejected") }
        XCTAssertEqual(try status([entry, entry]), .unknown)
        XCTAssertEqual(try status([entry], monthly: 6), .unknown)
        for change: [String: Any] in [["qualifiedCount": 4], ["bonusDaysGranted": 8], ["status": "pending"],
                                      ["bonusDaysGranted": 7.3], ["requiredCount": true], ["updatedAtMs": -1]] {
            XCTAssertEqual(try status([entry.merging(change) { _, new in new }]), .unknown)
        }
    }
}

@MainActor
private final class CountingReferralPort: ReferralBytePort {
    private(set) var calls = 0

    func exchange(_ operation: ReferralOperation, body: Data) async throws -> Data {
        calls += 1
        return Data(#"{"status":"no_reward","reason":"visit_only_no_benefit","bonusDays":0}"#.utf8)
    }
}
