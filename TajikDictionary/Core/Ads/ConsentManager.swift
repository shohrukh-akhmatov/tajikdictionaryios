import AppTrackingTransparency
import OSLog
@preconcurrency import UserMessagingPlatform
import UIKit

/// Google UMP wrapper: asks for GDPR/TCF consent where it is required (EEA, UK, Switzerland)
/// and exposes the privacy-options form for Settings.
@MainActor
enum ConsentManager {
    private static let logger = Logger(subsystem: "tj.tajikdictionary", category: "Consent")

    // UMP can return .required for its optional IDFA explainer even when
    // regional privacy options aren't required. Ask iOS first only when
    // we have an explicit non-GDPR signal and no competing privacy signal.
    nonisolated static func prefersNativeTrackingPrompt(
        consentRequired: Bool, privacyOptionsNotRequired: Bool, signals: TcfConsentSignals
    ) -> Bool {
        consentRequired && privacyOptionsNotRequired && signals.gdprApplies == 0 && !signals.hasGppSignal
    }

    private static var prefersNativePrompt: Bool {
        prefersNativeTrackingPrompt(
            consentRequired: ConsentInformation.shared.consentStatus == .required,
            privacyOptionsNotRequired: isPrivacyOptionsNotRequired,
            signals: TcfConsentSignals.from()
        )
    }

    static func requestTrackingIfNeeded(while eligible: @MainActor () -> Bool) async {
        func canAsk() -> Bool {
            !Task.isCancelled && UIApplication.shared.applicationState == .active &&
                ATTrackingManager.trackingAuthorizationStatus == .notDetermined && eligible()
        }
        guard canAsk() else { return }
        do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
        guard canAsk() else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }

    /// Refreshes consent info and shows the consent form if the user must answer it.
    /// Returns a fresh successful result only. Cached consent after an error is not a proof.
    static func gatherConsent(stillCurrent: @MainActor () -> Bool = { false },
                              mayPresent: @MainActor () -> Bool = { false }) async -> Bool {
        guard stillCurrent() else { return false }
        let parameters = RequestParameters()
        #if DEBUG
        if AdConfig.debugForceEEA {
            let debug = DebugSettings()
            debug.geography = .EEA
            parameters.debugSettings = debug
        }
        #endif

        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: parameters)
            guard stillCurrent(), mayPresent() else { return false }
            if prefersNativePrompt {
                await requestTrackingIfNeeded {
                    stillCurrent() && mayPresent() && prefersNativePrompt
                }
                // Never fall through to the cached explainer if interrupted.
                // Apple's answer does not grant permission to serve ads.
                guard !Task.isCancelled, stillCurrent(), mayPresent(),
                      ATTrackingManager.trackingAuthorizationStatus != .notDetermined else { return false }
                try await ConsentInformation.shared.requestConsentInfoUpdate(with: parameters)
                guard !Task.isCancelled, stillCurrent(), mayPresent() else { return false }
                // UMP may keep its first response cached for this session,
                // even after a denial. Defer ads until a later successful
                // refresh instead of loading that same IDFA message.
                guard !prefersNativePrompt else { return false }
            }
            // The combined convenience API loads asynchronously and can present
            // after the learner leaves the admitted browse page. Load first,
            // then recheck the exact current route immediately before presenting.
            if ConsentInformation.shared.consentStatus == .required {
                let form = try await ConsentForm.load()
                guard stillCurrent(), mayPresent(),
                      let presenter = UIApplication.topViewController(),
                      stillCurrent(), mayPresent() else { return false }
                try await form.present(from: presenter)
            }
        } catch {
            let err = error as NSError
            logger.error("UMP consent error: \(err.domain, privacy: .public) code=\(err.code)")
            return false
        }
        return stillCurrent() && ConsentInformation.shared.canRequestAds
    }

    static var canRequestAds: Bool {
        ConsentInformation.shared.canRequestAds
    }

    /// True when the user is in a region where they must be able to change their choice later.
    static var isPrivacyOptionsRequired: Bool {
        ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }

    static var isPrivacyOptionsNotRequired: Bool {
        ConsentInformation.shared.privacyOptionsRequirementStatus == .notRequired
    }

    enum PrivacyManagementResult: Equatable {
        case presented, notRequired, unavailable
    }

    /// Explicit Settings action only. Refresh status before using UMP forms.
    /// A form's successful dismissal is not an ads-serving authorization.
    static func managePrivacy(stillCurrent: @MainActor () -> Bool,
                              mayPresent: @MainActor () -> Bool) async -> PrivacyManagementResult {
        guard stillCurrent(), mayPresent() else { return .unavailable }
        let parameters = RequestParameters()
        #if DEBUG
        if AdConfig.debugForceEEA {
            let debug = DebugSettings()
            debug.geography = .EEA
            parameters.debugSettings = debug
        }
        #endif
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: parameters)
            guard stillCurrent(), mayPresent() else { return .unavailable }
            // Tracking belongs to the normal browse flow, never Settings.
            if prefersNativePrompt { return .notRequired }
            if ConsentInformation.shared.consentStatus == .required {
                let form = try await ConsentForm.load()
                guard stillCurrent(), mayPresent(),
                      let presenter = UIApplication.topViewController(),
                      stillCurrent(), mayPresent() else { return .unavailable }
                try await form.present(from: presenter)
            } else if ConsentInformation.shared.privacyOptionsRequirementStatus == .required {
                guard stillCurrent(), mayPresent(),
                      let presenter = UIApplication.topViewController(),
                      stillCurrent(), mayPresent() else { return .unavailable }
                try await ConsentForm.presentPrivacyOptionsForm(from: presenter)
            } else if ConsentInformation.shared.privacyOptionsRequirementStatus == .notRequired {
                return .notRequired
            } else {
                return .unavailable
            }
        } catch {
            logger.error("UMP privacy management did not complete")
            return .unavailable
        }
        return stillCurrent() ? .presented : .unavailable
    }

    /// UMP decided no consent is needed here (outside GDPR regions). Used by `TcfConsentSignals`
    /// when UMP wrote no `IABTCF_gdprApplies` value.
    static var isConsentObtained: Bool {
        ConsentInformation.shared.consentStatus == .obtained
    }

    static var isConsentNotRequired: Bool {
        ConsentInformation.shared.consentStatus == .notRequired
    }
}

extension UIApplication {
    /// The view controller at the top of the key window, used to present consent forms and full-screen ads.
    @MainActor
    static func topViewController() -> UIViewController? {
        let window = shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
