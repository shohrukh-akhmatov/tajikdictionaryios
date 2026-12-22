import CoreFoundation
import Foundation
import SwiftUI

private struct ReferralServiceKey: EnvironmentKey {
    /// Production default is strictly nil: no live referral endpoint is enabled.
    static let defaultValue: ReferralWireService? = nil
}

extension EnvironmentValues {
    var referralService: ReferralWireService? {
        get { self[ReferralServiceKey.self] }
        set { self[ReferralServiceKey.self] = newValue }
    }
}

enum ReferralOperation: String {
    case recordLinkVisit
    case attributeReferral
    case lookupAttribution
    case getOwnerStatus
}

enum ReferralStatusKind: String, Equatable {
    case pending, granted, expired, rejected, reversed, support
}

struct ReferralStatusEntry: Equatable {
    let attributionID: String
    let role: String
    let status: ReferralStatusKind
    let reason: String?
    let qualifiedCount: Int
    let requiredCount: Int
    let bonusDaysGranted: Int
    let updatedAtMs: Int64
}

enum ReferralReply: Equatable {
    case noRewardVisit
    case attribution(status: ReferralStatusKind, attributionID: String, termsVersion: String, expiresAtMs: Int64)
    case rejected(reason: String)
    case ownerStatus(termsVersion: String, rewardedThisMonth: Int, monthlyLimit: Int, bonusDaysThisYear: Int, annualBonusDayLimit: Int, entries: [ReferralStatusEntry])
    case unknown
    case unavailable
}

struct ReferralAttributeRequest: Equatable {
    let requestID: String
    let inviterUID: String
    let inviterBindingEpoch: String
    let termsVersion: String
    let inviteeConsentConfirmed: Bool

    init(requestID: String, inviterUID: String, inviterBindingEpoch: String,
         termsVersion: String = ReferralWire.termsVersion, inviteeConsentConfirmed: Bool) {
        self.requestID = requestID
        self.inviterUID = inviterUID
        self.inviterBindingEpoch = inviterBindingEpoch
        self.termsVersion = termsVersion
        self.inviteeConsentConfirmed = inviteeConsentConfirmed
    }
}

@MainActor
protocol ReferralBytePort: AnyObject {
    func exchange(_ operation: ReferralOperation, body: Data) async throws -> Data
}

@MainActor
final class ReferralWireService {
    private let port: ReferralBytePort
    init(port: ReferralBytePort) { self.port = port }

    func invoke(_ operation: ReferralOperation, body: Data) async -> ReferralReply {
        guard let bytes = try? await port.exchange(operation, body: body) else { return .unknown }
        return ReferralWire.decode(operation: operation, data: bytes)
    }
}

/// Strict ASCII JSON wire codec matching backend/referrals/referral-wire-fixture.json.
/// Zero-currency 7+7 policy: no coins, no click or install rewards.
enum ReferralWire {
    static let termsVersion = "referrals-7plus7-v1"
    static let requiredQualifiedPrompts = 5
    static let qualifyWindowDays = 14
    static let grantDays = 7
    static let monthlyInviterCap = 5
    static let annualBonusDayCap = 60
    static let maxReplyBytes = 16_384

    static func validID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) ||
                v == 46 || v == 95 || v == 58 || v == 45
        }
    }

    static func encodeAttributeRequest(_ request: ReferralAttributeRequest) -> Data? {
        guard validID(request.requestID), validID(request.inviterUID), validID(request.inviterBindingEpoch),
              request.inviteeConsentConfirmed, request.termsVersion == termsVersion else { return nil }
        let json = "{\"requestId\":\"\(request.requestID)\",\"inviterUid\":\"\(request.inviterUID)\",\"inviterBindingEpoch\":\"\(request.inviterBindingEpoch)\",\"termsVersion\":\"\(request.termsVersion)\",\"inviteeConsentConfirmed\":\(request.inviteeConsentConfirmed ? "true" : "false")}"
        return json.data(using: .ascii)
    }

    static func encodeLookupRequest(requestID: String) -> Data? {
        guard validID(requestID) else { return nil }
        return "{\"requestId\":\"\(requestID)\"}".data(using: .ascii)
    }

    // JSONSerialization bridges booleans and fractional values through NSNumber.
    // Never round a malformed benefit, counter or timestamp into a valid receipt.
    private static func integer(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(number.stringValue), value >= 0 else { return nil }
        return value
    }

    static func decode(operation: ReferralOperation, data: Data) -> ReferralReply {
        guard !data.isEmpty, data.count <= maxReplyBytes, data.allSatisfy({ $0 <= 127 }),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let status = obj["status"] as? String else { return .unknown }
        switch operation {
        case .recordLinkVisit:
            guard status == "no_reward",
                  let reason = obj["reason"] as? String, reason == "visit_only_no_benefit",
                  let bonus = integer(obj["bonusDays"]), bonus == 0 else { return .unknown }
            return .noRewardVisit
        case .attributeReferral, .lookupAttribution:
            if status == "unknown" { return .unknown }
            if status == "unavailable" { return .unavailable }
            if status == "rejected" {
                guard let reason = obj["reason"] as? String, validID(reason) else { return .unknown }
                return .rejected(reason: reason)
            }
            guard let kind = ReferralStatusKind(rawValue: status),
                  let attrID = obj["attributionId"] as? String, validID(attrID),
                  let terms = obj["termsVersion"] as? String, terms == termsVersion,
                  let expires = integer(obj["expiresAtMs"]), expires > 0 else { return .unknown }
            return .attribution(status: kind, attributionID: attrID, termsVersion: terms, expiresAtMs: Int64(expires))
        case .getOwnerStatus:
            if status == "unavailable" { return .unavailable }
            guard status == "ok",
                  let terms = obj["termsVersion"] as? String, terms == termsVersion,
                  let monthly = integer(obj["rewardedThisMonth"]),
                  let monthlyLimit = integer(obj["monthlyLimit"]), monthlyLimit == monthlyInviterCap, monthly <= monthlyLimit,
                  let annual = integer(obj["bonusDaysThisYear"]),
                  let annualLimit = integer(obj["annualBonusDayLimit"]), annualLimit == annualBonusDayCap, annual <= annualLimit,
                  let rawEntries = obj["entries"] as? [[String: Any]], rawEntries.count <= 64
            else { return .unknown }
            var entries: [ReferralStatusEntry] = []
            var seen = Set<String>()
            entries.reserveCapacity(rawEntries.count)
            for item in rawEntries {
                guard let attrID = item["attributionId"] as? String, validID(attrID), seen.insert(attrID).inserted,
                      let role = item["role"] as? String, role == "inviter" || role == "invitee",
                      let statusStr = item["status"] as? String, let kind = ReferralStatusKind(rawValue: statusStr),
                      let qualified = integer(item["qualifiedCount"]),
                      let required = integer(item["requiredCount"]), required == requiredQualifiedPrompts,
                      let bonusDays = integer(item["bonusDaysGranted"]),
                      bonusDays == (kind == .granted ? grantDays : 0),
                      kind != .granted || qualified >= required,
                      let updatedAt = integer(item["updatedAtMs"])
                else { return .unknown }
                let reasonValue: String?
                if item["reason"] == nil || item["reason"] is NSNull {
                    reasonValue = nil
                } else if let r = item["reason"] as? String, validID(r) {
                    reasonValue = r
                } else {
                    return .unknown
                }
                entries.append(ReferralStatusEntry(
                    attributionID: attrID, role: role, status: kind, reason: reasonValue,
                    qualifiedCount: qualified, requiredCount: required,
                    bonusDaysGranted: bonusDays, updatedAtMs: Int64(updatedAt)
                ))
            }
            return .ownerStatus(termsVersion: terms, rewardedThisMonth: monthly, monthlyLimit: monthlyLimit,
                                bonusDaysThisYear: annual, annualBonusDayLimit: annualLimit, entries: entries)
        }
    }
}

/// Explicit consent & adult eligibility gate required before Share or Accept.
/// Child profiles are excluded; clicks/installs alone earn nothing.
enum ReferralConsentGate {
    static func canShareOrAccept(serviceAvailable: Bool, ownerRegistered: Bool, profileKind: ProfileKind,
                                 termsShownBeforeAction: Bool, explicitConsentConfirmed: Bool,
                                 termsVersion: String) -> Bool {
        serviceAvailable && ownerRegistered && profileKind == .adult &&
            termsShownBeforeAction && explicitConsentConfirmed &&
            termsVersion == ReferralWire.termsVersion
    }
}

/// Plus-only cloud sync/restore consent & ownership gate (CORE-23).
/// Respects the iOS binding-reader HOLD — never creates or uses a binding reader.
enum CloudRestoreAdmission {
    static func canRestoreFromCloud(plan: StudyPlan, profileKind: ProfileKind,
                                    explicitConsentConfirmed: Bool, sameOwnerVerified: Bool,
                                    freshReadbackVerified: Bool) -> Bool {
        (plan == .plus || plan == .pro) && profileKind == .adult &&
            explicitConsentConfirmed && sameOwnerVerified && freshReadbackVerified
    }

    static func isLocalExportFreeAndAccountless(isSignedIn: Bool) -> Bool { true }
    static func isEssentialLearningFreeWithoutAdsOrPlus(isSignedIn: Bool) -> Bool { true }
}
