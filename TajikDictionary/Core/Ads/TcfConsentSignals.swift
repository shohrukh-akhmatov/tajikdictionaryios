import Foundation
import CoreFoundation

/// The IAB TCF values UMP stores in UserDefaults, translated into each network's switch.
/// Same rules as the Android app. Google's classic iOS SDK reads TCF itself; Yandex only takes
/// one boolean, so it is derived here before the first Yandex request.
struct TcfConsentSignals: Sendable, Equatable {
    var gdprApplies: Int?
    var purposeConsents: String?
    var additionalConsent: String?
    var hasGppSignal: Bool = false

    /// Yandex's Google Additional Consent ID (not an IAB GVL vendor ID).
    static let yandexAdditionalConsentId = 1033

    static func from(_ defaults: UserDefaults = .standard) -> TcfConsentSignals {
        // An actually absent key is distinct from malformed stored consent.
        let raw = defaults.object(forKey: "IABTCF_gdprApplies")
        let gdpr: Int?
        if raw == nil {
            gdpr = nil
        } else if let number = raw as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  !["f", "d"].contains(String(cString: number.objCType)),
                  number.doubleValue == 0 || number.doubleValue == 1 {
            gdpr = number.intValue
        } else {
            gdpr = -1
        }
        let hasGpp = Self.hasStoredSignal(defaults.object(forKey: "IABGPP_HDR_GppString")) ||
            Self.hasStoredSignal(defaults.object(forKey: "IABGPP_GppSID"))
        return TcfConsentSignals(
            gdprApplies: gdpr,
            purposeConsents: defaults.object(forKey: "IABTCF_PurposeConsents") as? String,
            additionalConsent: defaults.object(forKey: "IABTCF_AddtlConsent") as? String,
            hasGppSignal: hasGpp
        )
    }

    private static func hasStoredSignal(_ raw: Any?) -> Bool {
        guard let raw else { return false }
        if let string = raw as? String {
            return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true // Non-string stored under a GPP key is malformed: fail closed.
    }

    private func isUnrestrictedOutsideGdpr(
        consentNotRequired: Bool,
        privacyOptionsNotRequired: Bool,
        privacyOptionsRequired: Bool
    ) -> Bool {
        // UMP consent status and privacy-options status answer different
        // questions. An unresolved GPP signal or known privacy-options
        // requirement must not be overridden by consentStatus.notRequired.
        guard !hasGppSignal, !privacyOptionsRequired else { return false }
        return consentNotRequired || (gdprApplies == 0 && privacyOptionsNotRequired)
    }

    /// TCF purpose 1: store and/or access information on a device.
    func allowsStorage(consentNotRequired: Bool) -> Bool {
        switch gdprApplies {
        case 0: return true
        case 1: return !consentNotRequired && hasConsent(for: 1)
        case nil: return consentNotRequired
        default: return false
        }
    }

    /// Yandex may use personal data: storage, plus Yandex in Google's Additional Consent list when GDPR applies.
    func allowsYandex(
        consentNotRequired: Bool,
        privacyOptionsNotRequired: Bool = false,
        privacyOptionsRequired: Bool = false
    ) -> Bool {
        guard allowsStorage(consentNotRequired: consentNotRequired) else { return false }
        guard gdprApplies == 1 else {
            return isUnrestrictedOutsideGdpr(
                consentNotRequired: consentNotRequired,
                privacyOptionsNotRequired: privacyOptionsNotRequired,
                privacyOptionsRequired: privacyOptionsRequired
            )
        }
        return hasAdditionalConsent(for: Self.yandexAdditionalConsentId)
    }

    /// TCF purposes 3 and 4 require storage as well; otherwise keep personalization off.
    func allowsPersonalization(
        consentNotRequired: Bool,
        privacyOptionsNotRequired: Bool = false,
        privacyOptionsRequired: Bool = false
    ) -> Bool {
        guard allowsStorage(consentNotRequired: consentNotRequired) else { return false }
        guard gdprApplies == 1 else {
            return isUnrestrictedOutsideGdpr(
                consentNotRequired: consentNotRequired,
                privacyOptionsNotRequired: privacyOptionsNotRequired,
                privacyOptionsRequired: privacyOptionsRequired
            )
        }
        return hasConsent(for: 3) && hasConsent(for: 4)
    }

    /// Structural guard only; the Google-certified CMP and SDK decide actual LTD eligibility.
    func allowsGoogleLimited(consentObtained: Bool, tcString: String?) -> Bool {
        guard consentObtained, gdprApplies == 1,
              let bits = purposeConsents, bits.first == "0", bits.allSatisfy({ $0 == "0" || $0 == "1" }),
              let tcString, !tcString.isEmpty else { return false }
        let segments = tcString.split(separator: ".", omittingEmptySubsequences: false)
        return tcString.first == "C" && segments.allSatisfy { segment in
            !segment.isEmpty && segment.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
        }
    }

    private func hasConsent(for oneBasedId: Int) -> Bool {
        guard let purposeConsents, purposeConsents.count >= oneBasedId,
              purposeConsents.allSatisfy({ $0 == "0" || $0 == "1" }) else { return false }
        return Array(purposeConsents)[oneBasedId - 1] == "1"
    }

    /// AC strings look like `2~1033.89~dv.…`; the second `~` field lists the consented vendors.
    private func hasAdditionalConsent(for vendorId: Int) -> Bool {
        let fields = (additionalConsent ?? "").split(separator: "~", omittingEmptySubsequences: false)
        guard fields.count >= 2, let consented = Self.parseProviderIds(fields[1]) else { return false }
        switch fields[0] {
        case "1":
            guard fields.count == 2 else { return false }
        case "2":
            guard fields.count == 3 else { return false }
            let disclosed = fields[2]
            if disclosed != "dv" {
                guard disclosed.hasPrefix("dv."), Self.parseProviderIds(disclosed.dropFirst(3)) != nil else { return false }
            }
        default: return false
        }
        return consented.contains(vendorId)
    }

    private static func parseProviderIds(_ list: Substring) -> [Int]? {
        guard !list.isEmpty else { return [] }
        var ids: [Int] = []
        for token in list.split(separator: ".", omittingEmptySubsequences: false) {
            guard !token.isEmpty, token.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                  let id = Int(token), id > 0, id <= Int(Int32.max) else { return nil }
            ids.append(id)
        }
        return ids
    }
}
