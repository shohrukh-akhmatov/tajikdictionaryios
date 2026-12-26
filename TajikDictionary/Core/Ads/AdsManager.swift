import AppTrackingTransparency
import CoreFoundation
import Foundation
@preconcurrency import GoogleMobileAds
import Observation
import OSLog
import UIKit
@preconcurrency import YandexMobileAds

/// Owns the ad lifecycle, mirroring the Android app's `AdsManager`:
/// consent first (Google UMP), then Yandex Mobile Ads and Google Mobile Ads (15 s cap).
/// Every slot is a waterfall: Yandex first, AdMob when Yandex fails or doesn't answer in 30 s,
/// guarded by the `AdsAvailability` circuit breaker. No ad is requested until `canShowAds` is true.
@MainActor
@Observable
final class AdsManager {
    static let shared = AdsManager()

    /// True once consent allows ad requests and both SDKs are initialized.
    /// Turned off while the privacy form is open, which removes every banner.
    private(set) var canShowAds = false
    /// Drives the "Privacy settings" row in Settings.
    private(set) var isPrivacyOptionsRequired = false
    /// A stale physical consent operation drained; Root may re-evaluate the new mounted adult.
    private(set) var consentDrainGeneration = 0
    private(set) var authorityGeneration = UUID()
    private(set) var bannerConsentGeneration = UUID()

    enum StartupStatus: String {
        case awaitingBrowse, checkingConsent, consentUnavailable, initializing, sdkUnavailable, ready
    }
    private(set) var startupStatus: StartupStatus = .awaitingBrowse

    /// Technical diagnostic codes only; no account, device, vendor or error payload.
    var diagnosticCode: String {
        guard AdConfig.canLoadBanners else { return "disabled_build" }
        guard !isAdsSuppressed, !isChildProfileActive else { return "suppressed" }
        return startupStatus.rawValue
    }

    func localizedDiagnosticStatus() -> String {
        guard AdConfig.canLoadBanners else { return AppLanguage.localized("Demo ads disabled in this build") }
        guard !isAdsSuppressed, !isChildProfileActive else { return AppLanguage.localized("Ads suppressed for this learner") }
        switch startupStatus {
        case .awaitingBrowse: return AppLanguage.localized("Open an eligible browse page")
        case .checkingConsent: return AppLanguage.localized("Checking ad consent")
        case .consentUnavailable: return AppLanguage.localized("Ad consent unavailable")
        case .initializing: return AppLanguage.localized("Initializing ad providers")
        case .sdkUnavailable: return AppLanguage.localized("Ad providers unavailable")
        case .ready: return AppLanguage.localized("Demo ad providers ready")
        }
    }

    /// Process-local identity tied to a mounted adult receipt. All callers must recheck the
    /// exact owner/incarnation and active presentation synchronously in this predicate.
    @MainActor
    final class AdultAuthority {
        let stillCurrent: @MainActor () -> Bool
        let mayDispatch: @MainActor () -> Bool
        let mayStart: @MainActor () -> Bool
        fileprivate var retired = false
        init(stillCurrent: @escaping @MainActor () -> Bool,
             mayDispatch: @escaping @MainActor () -> Bool,
             mayStart: (@MainActor () -> Bool)? = nil) {
            self.stillCurrent = stillCurrent
            self.mayDispatch = mayDispatch
            self.mayStart = mayStart ?? mayDispatch
        }
        convenience init(stillCurrent: @escaping @MainActor () -> Bool) {
            self.init(stillCurrent: stillCurrent, mayDispatch: stillCurrent)
        }
    }
    @ObservationIgnored private var adultAuthority: AdultAuthority?

    func bindAdultAuthority(_ authority: AdultAuthority) {
        guard adultAuthority !== authority else { _ = current(authority); return }
        guard !authority.retired, !isChildProfileActive, authority.stillCurrent() else {
            authority.retired = true
            return // A stale incoming proof cannot evict an unrelated valid adult.
        }
        revokeAdultWork()
        adultAuthority = authority
        authorityGeneration = UUID()
    }

    func releaseAdultAuthority(_ authority: AdultAuthority) {
        if adultAuthority === authority { revokeAdultWork() }
    }

    private func current(_ authority: AdultAuthority?) -> Bool {
        guard let authority, !authority.retired, adultAuthority === authority else { return false }
        guard !isChildProfileActive, authority.stillCurrent() else {
            revokeAdultWork()
            return false
        }
        return true
    }

    func admitsAdSdkStart(_ authority: AdultAuthority) -> Bool { current(authority) && authority.mayDispatch() }
    func admitsInitialAdStartup(_ authority: AdultAuthority) -> Bool {
        admitsAdSdkStart(authority) && authority.mayStart()
    }

    // Only a current bound adult may acquire a startup ticket; unlike a
    // load ticket this does not demand that the SDKs have already started.
    func captureAdStartupTicket() -> AdultAuthority? {
        guard let authority = adultAuthority, admitsAdSdkStart(authority),
              AdConfig.canLoadBanners, !isAdsSuppressed else { return nil }
        return authority
    }

    func admitsStartup(_ authority: AdultAuthority, leaf: (@MainActor () -> Bool)?) -> Bool {
        admitsAdSdkStart(authority) && (leaf?() ?? authority.mayStart())
    }

    func captureAdLoadTicket() -> AdultAuthority? {
        guard let authority = adultAuthority, admitsAdSdkStart(authority), canShowAds, !isAdsSuppressed else { return nil }
        return authority
    }

    func isAdLoadCurrent(_ ticket: AdultAuthority) -> Bool {
        guard current(ticket), canShowAds, !isAdsSuppressed, let proof = confirmedConsent else { return false }
        return proof.authority === ticket && consentAllowsSdk(proof)
    }

    func mayDispatchAdLoad(_ ticket: AdultAuthority) -> Bool {
        AdConfig.canLoadBanners && isAdLoadCurrent(ticket) && admitsAdSdkStart(ticket)
    }

    /// Selection and each actual load use the still-current consent proof AND
    /// the independent SDK acknowledgement for that network.
    func mayRequestBanner(_ provider: BannerProvider, authority: AdultAuthority) -> Bool {
        guard mayDispatchAdLoad(authority), let proof = confirmedConsent,
              consentAllowsSdk(proof) else { return false }
        switch provider {
        case .yandex:
            return yandexInit.acknowledged && TcfConsentSignals.from()
                .allowsYandex(
                    consentNotRequired: ConsentManager.isConsentNotRequired,
                    privacyOptionsNotRequired: ConsentManager.isPrivacyOptionsNotRequired,
                    privacyOptionsRequired: ConsentManager.isPrivacyOptionsRequired
                )
        case .google: return googleInit.acknowledged
        case .exhausted: return false
        }
    }

    private func revokeAdultWork() {
        adultAuthority?.retired = true
        adultAuthority = nil
        authorityGeneration = UUID()
        bannerConsentGeneration = UUID()
        startupStatus = .awaitingBrowse
        confirmedConsent = nil
        privacyFormShowing = false
        // A physically outstanding UMP operation keeps its own identity until it returns.
        canShowAds = false
        yandexConsent.revoke { YandexAds.setUserConsent($0) }
        isPrivacyOptionsRequired = false
    }
    /// True when the active learner profile is a child profile (no banners, no interstitials, no preloads).
    var isChildProfileActive = false {
        didSet {
            guard isChildProfileActive else { return }
            revokeAdultWork()
        }
    }
    var isAdsSuppressed = false {
        didSet {
            if oldValue != isAdsSuppressed { bannerConsentGeneration = UUID() }
        }
    }

    private static let sdkInitTimeout: Duration = .seconds(15)
    // Google documents a 30-second initialization callback timeout.
    private static let googleInitTimeout: Duration = .seconds(35)
    /// Only hit if the privacy form's callback is genuinely lost (the user may be reading it).
    private static let privacyFormTimeout: Duration = .seconds(5 * 60)

    private struct ConsentSnapshot: Equatable {
        let signals: TcfConsentSignals
        let tcString: String?
        let notRequired: Bool
        let obtained: Bool
        let privacyOptionsNotRequired: Bool
        let privacyOptionsRequired: Bool
        var limited: Bool { !notRequired && signals.allowsGoogleLimited(consentObtained: obtained, tcString: tcString) }
        var allowed: Bool { signals.allowsStorage(consentNotRequired: notRequired) || limited }
    }

    private func currentConsentSnapshot() -> ConsentSnapshot? {
        guard ConsentManager.canRequestAds else { return nil }
        let notRequired = ConsentManager.isConsentNotRequired
        let obtained = ConsentManager.isConsentObtained
        guard notRequired != obtained else { return nil }
        return ConsentSnapshot(signals: TcfConsentSignals.from(),
            tcString: UserDefaults.standard.object(forKey: "IABTCF_TCString") as? String,
            notRequired: notRequired, obtained: obtained,
            privacyOptionsNotRequired: ConsentManager.isPrivacyOptionsNotRequired,
            privacyOptionsRequired: ConsentManager.isPrivacyOptionsRequired)
    }

    @MainActor
    private final class ConsentAttempt {
        let authority: AdultAuthority
        var timedOut = false
        var snapshot: ConsentSnapshot?
        init(_ authority: AdultAuthority) { self.authority = authority }
    }

    @ObservationIgnored private var consentAttempt: ConsentAttempt?
    @ObservationIgnored private var confirmedConsent: ConsentAttempt?
    @ObservationIgnored private var activeSdkFlow: ConsentAttempt?
    @ObservationIgnored private let yandexInit = SdkInitLeg()
    @ObservationIgnored private let googleInit = SdkInitLeg()
    @ObservationIgnored private var googleStartedLimited: Bool?
    @ObservationIgnored private var privacyFormShowing = false
    @ObservationIgnored private var yandexConsent = YandexConsentLatch()

    private init() {}

    // MARK: - Consent and SDKs

    /// Retry after a fresh mounted adult regains presentation, but never duplicate a UMP call.
    func start(authority: AdultAuthority? = nil, leaf: (@MainActor () -> Bool)? = nil) async {
        guard let authority, admitsStartup(authority, leaf: leaf), AdConfig.canLoadBanners, !isAdsSuppressed,
              BannerPlacement.allCases.contains(where: { AdConfig.slot(for: $0).configured }),
              consentAttempt == nil, !privacyFormShowing else { return }
        if let proof = confirmedConsent, proof.authority === authority {
            if !canShowAds { await finishConsentFlow(proof, leaf: leaf) }
            return
        }
        let attempt = ConsentAttempt(authority)
        consentAttempt = attempt
        bannerConsentGeneration = UUID()
        startupStatus = .checkingConsent
        Self.log("Starting ad consent check")
        // Conservative defaults before either SDK can start.
        YandexAds.setLocationTracking(false)
        yandexConsent.apply(false) { YandexAds.setUserConsent($0) }

        let confirmed = await ConsentManager.gatherConsent(
            stillCurrent: { [weak self] in
                self?.consentAttempt === attempt && self?.current(authority) == true
            },
            mayPresent: { [weak self] in self?.admitsStartup(authority, leaf: leaf) == true }
        )
        let stillAdmitted = admitsStartup(authority, leaf: leaf)
        guard completeConsentAttempt(attempt, confirmed: confirmed) else {
            if current(authority) {
                startupStatus = stillAdmitted ? .consentUnavailable : .awaitingBrowse
                Self.log(stillAdmitted ? "Ad consent unavailable" : "Ad consent deferred; awaiting browse")
                // A physical attempt belongs to its exact route. Other slots
                // that became eligible while it drained may now try once.
                if !stillAdmitted { consentDrainGeneration &+= 1 }
            }
            return
        }
        await finishConsentFlow(attempt, leaf: leaf)
    }

    /// Settings → Privacy settings. This path never grants an ads-serving proof.
    func presentPrivacyOptions(stillCurrentVisit: @MainActor () -> Bool) async -> ConsentManager.PrivacyManagementResult {
        guard let authority = adultAuthority, admitsAdSdkStart(authority), AdConfig.canLoadBanners,
              stillCurrentVisit(), consentAttempt == nil, !privacyFormShowing else { return .unavailable }
        let attempt = ConsentAttempt(authority)
        consentAttempt = attempt
        confirmedConsent = nil
        bannerConsentGeneration = UUID()
        privacyFormShowing = true
        canShowAds = false
        yandexConsent.revoke { YandexAds.setUserConsent($0) }
        let watchdog = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.privacyFormTimeout) } catch { return }
            guard let self, self.consentAttempt === attempt else { return }
            attempt.timedOut = true
            // Keep the physical operation pending and ads unavailable until the exact callback.
            if self.current(authority) { self.canShowAds = false }
        }
        let outcome = await ConsentManager.managePrivacy(stillCurrent: { [weak self] in
            !Task.isCancelled && stillCurrentVisit() && !attempt.timedOut &&
                self?.consentAttempt === attempt && self?.current(authority) == true
        }, mayPresent: { [weak self] in
            !Task.isCancelled && stillCurrentVisit() && !attempt.timedOut &&
                self?.admitsAdSdkStart(authority) == true
        })
        watchdog.cancel()
        guard consentAttempt === attempt else { return .unavailable }
        consentAttempt = nil
        guard current(authority) else {
            if current(adultAuthority) { consentDrainGeneration &+= 1 }
            return .unavailable
        }
        privacyFormShowing = false
        // UMP may now have fresh choices, including a denial. Never turn a
        // Settings callback into an app ad proof or run finishConsentFlow here.
        confirmedConsent = nil
        canShowAds = false
        isPrivacyOptionsRequired = ConsentManager.isPrivacyOptionsRequired
        startupStatus = .awaitingBrowse
        consentDrainGeneration &+= 1
        let visitStillCurrent = !Task.isCancelled && stillCurrentVisit() && !attempt.timedOut
        if visitStillCurrent, outcome == .presented, let snapshot = currentConsentSnapshot() {
            restrictForLimitedConsent(snapshot)
        }
        return visitStillCurrent ? outcome : .unavailable
    }

    private func completeConsentAttempt(_ attempt: ConsentAttempt, confirmed: Bool) -> Bool {
        guard consentAttempt === attempt else { return false }
        consentAttempt = nil
        guard current(attempt.authority) else {
            if current(adultAuthority) { consentDrainGeneration &+= 1 }
            return false
        }
        privacyFormShowing = false
        isPrivacyOptionsRequired = ConsentManager.isPrivacyOptionsRequired
        guard confirmed, !attempt.timedOut, let snapshot = currentConsentSnapshot(), snapshot.allowed else {
            confirmedConsent = nil
            canShowAds = false
            return false
        }
        restrictForLimitedConsent(snapshot)
        attempt.snapshot = snapshot
        confirmedConsent = attempt
        return true
    }

    private func consentAllowsSdk(_ proof: ConsentAttempt) -> Bool {
        guard AdConfig.canLoadBanners, !isAdsSuppressed, admitsAdSdkStart(proof.authority), confirmedConsent === proof,
              !privacyFormShowing, consentAttempt == nil,
              let saved = proof.snapshot, saved == currentConsentSnapshot(), saved.allowed else { return false }
        // No mode switch from an already dispatched ordinary initialization.
        // Its internal preload/refresh behavior must be verified before reuse for LTD.
        if saved.limited {
            guard googleStartedLimited != false,
                  let flag = UserDefaults.standard.object(forKey: "gad_has_consent_for_cookies") as? NSNumber,
                  CFGetTypeID(flag) != CFBooleanGetTypeID(),
                  !["f", "d"].contains(String(cString: flag.objCType)),
                  flag.doubleValue == 0 else { return false }
        }
        return true
    }

    private func consentAllowsInitialization(_ proof: ConsentAttempt, leaf: (@MainActor () -> Bool)?) -> Bool {
        consentAllowsSdk(proof) && admitsStartup(proof.authority, leaf: leaf)
    }

    private func finishConsentFlow(_ proof: ConsentAttempt, leaf: (@MainActor () -> Bool)? = nil) async {
        guard activeSdkFlow !== proof else { return }
        guard consentAllowsSdk(proof) else {
            if current(proof.authority), confirmedConsent === proof {
                if !admitsStartup(proof.authority, leaf: leaf) {
                    startupStatus = .awaitingBrowse
                    consentDrainGeneration &+= 1
                } else {
                    startupStatus = .consentUnavailable
                }
            }
            return
        }
        activeSdkFlow = proof
        defer { if activeSdkFlow === proof { activeSdkFlow = nil } }
        // An explicit privacy form may have completed on Settings: known
        // initialized providers can resume later, but first startup is deferred
        // until the Root's ordinary browse surface is current.
        guard consentAllowsInitialization(proof, leaf: leaf) else {
            startupStatus = .awaitingBrowse
            consentDrainGeneration &+= 1
            return
        }
        startupStatus = .initializing
        Self.log("Initializing ad SDKs")
        applyYandexConsent()
        await requestTrackingAuthorizationIfNeeded(proof, leaf: leaf)
        guard !Task.isCancelled, consentAllowsInitialization(proof, leaf: leaf) else {
            if current(proof.authority), confirmedConsent === proof {
                startupStatus = .awaitingBrowse
                Self.log("Ad consent deferred; awaiting browse")
                consentDrainGeneration &+= 1
            }
            return
        }
        await initializeSDKsIfNeeded(proof, leaf: leaf)
        guard consentAllowsInitialization(proof, leaf: leaf) else {
            if current(proof.authority), confirmedConsent === proof {
                startupStatus = .awaitingBrowse
                Self.log("Ad consent deferred; awaiting browse")
                consentDrainGeneration &+= 1
            }
            return
        }
        let yandexAllowedNow = TcfConsentSignals.from()
            .allowsYandex(
                consentNotRequired: ConsentManager.isConsentNotRequired,
                privacyOptionsNotRequired: ConsentManager.isPrivacyOptionsNotRequired,
                privacyOptionsRequired: ConsentManager.isPrivacyOptionsRequired
            )
        guard googleInit.acknowledged || (yandexInit.acknowledged && yandexAllowedNow) else {
            startupStatus = .sdkUnavailable
            Self.log("Ad providers unavailable after init")
            return
        }
        canShowAds = true
        startupStatus = .ready
        Self.log("Ad providers ready")
    }

    /// Matches Somoni's ATT gate: ask only when personalization is permitted by UMP/TCF
    /// (outside GDPR, or inside GDPR when TCF storage + personalization purposes 3 & 4 are granted).
    nonisolated static func mayRequestTrackingAuthorization(
        signals: TcfConsentSignals,
        consentNotRequired: Bool,
        privacyOptionsNotRequired: Bool = false,
        privacyOptionsRequired: Bool = false
    ) -> Bool {
        signals.allowsPersonalization(
            consentNotRequired: consentNotRequired,
            privacyOptionsNotRequired: privacyOptionsNotRequired,
            privacyOptionsRequired: privacyOptionsRequired
        )
    }

    private func requestTrackingAuthorizationIfNeeded(_ proof: ConsentAttempt,
                                                      leaf: (@MainActor () -> Bool)?) async {
        guard !Task.isCancelled, consentAllowsInitialization(proof, leaf: leaf),
              ATTrackingManager.trackingAuthorizationStatus == .notDetermined,
              Self.mayRequestTrackingAuthorization(
                  signals: TcfConsentSignals.from(),
                  consentNotRequired: ConsentManager.isConsentNotRequired,
                  privacyOptionsNotRequired: ConsentManager.isPrivacyOptionsNotRequired,
                  privacyOptionsRequired: ConsentManager.isPrivacyOptionsRequired
              ),
              UIApplication.shared.applicationState == .active else { return }
        do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
        guard !Task.isCancelled, consentAllowsInitialization(proof, leaf: leaf),
              UIApplication.shared.applicationState == .active,
              ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        _ = await ATTrackingManager.requestTrackingAuthorization()
    }

    /// Yandex takes one boolean, derived from UMP's TCF values (purpose 1 + Additional Consent 1033
    /// where GDPR applies). Google's SDK reads the TCF values itself.
    private func applyYandexConsent() {
        let signals = TcfConsentSignals.from()
        let notRequired = ConsentManager.isConsentNotRequired
        let privacyOptionsNotRequired = ConsentManager.isPrivacyOptionsNotRequired
        let privacyOptionsRequired = ConsentManager.isPrivacyOptionsRequired
        let allowsPersonalization = signals.allowsPersonalization(
            consentNotRequired: notRequired,
            privacyOptionsNotRequired: privacyOptionsNotRequired,
            privacyOptionsRequired: privacyOptionsRequired
        )
        let allowsYandex = signals.allowsYandex(
            consentNotRequired: notRequired,
            privacyOptionsNotRequired: privacyOptionsNotRequired,
            privacyOptionsRequired: privacyOptionsRequired
        )
        yandexConsent.apply(allowsYandex && allowsPersonalization) { YandexAds.setUserConsent($0) }
    }

    /// A genuine denial immediately tightens any prior Google session. This
    /// never starts an SDK in Settings and never grants ad eligibility.
    private func restrictForLimitedConsent(_ snapshot: ConsentSnapshot) {
        guard snapshot.limited else { return }
        UserDefaults.standard.set(0, forKey: "gad_has_consent_for_cookies")
        if googleStartedLimited != nil {
            MobileAds.shared.requestConfiguration.publisherPrivacyPersonalizationState = .disabled
        }
    }

    private func applyGooglePrivacy(_ snapshot: ConsentSnapshot) {
        restrictForLimitedConsent(snapshot)
        let existingRestriction = (UserDefaults.standard.object(forKey: "gad_has_consent_for_cookies") as? NSNumber)?.intValue == 0
        if snapshot.limited || existingRestriction || !snapshot.signals.allowsPersonalization(
            consentNotRequired: snapshot.notRequired,
            privacyOptionsNotRequired: snapshot.privacyOptionsNotRequired,
            privacyOptionsRequired: snapshot.privacyOptionsRequired
        ) {
            MobileAds.shared.requestConfiguration.publisherPrivacyPersonalizationState = .disabled
        }
    }

    func prepareGoogleBannerRequest(_ authority: AdultAuthority) -> Bool {
        guard mayRequestBanner(.google, authority: authority), let snapshot = confirmedConsent?.snapshot else { return false }
        applyGooglePrivacy(snapshot)
        return true
    }

    private func initializeSDKsIfNeeded(_ proof: ConsentAttempt, leaf: (@MainActor () -> Bool)?) async {
        // A failed or denied Yandex initialization must not prevent Google
        // from becoming eligible under the same verified consent proof.
        _ = await awaitSdkLeg(yandexInit, proof: proof, leaf: leaf, timeout: Self.sdkInitTimeout, providerAllowed: {
            TcfConsentSignals.from().allowsYandex(
                consentNotRequired: ConsentManager.isConsentNotRequired,
                privacyOptionsNotRequired: ConsentManager.isPrivacyOptionsNotRequired,
                privacyOptionsRequired: ConsentManager.isPrivacyOptionsRequired
            )
        }, operation: {
            let callback = ResumeOnce()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                YandexAds.initializeSDK {
                    Task { @MainActor in
                        if callback.claim() { continuation.resume() }
                    }
                }
            }
        })
        _ = await awaitSdkLeg(googleInit, proof: proof, leaf: leaf, timeout: Self.googleInitTimeout, operation: { [weak self] in
            guard let self, let snapshot = proof.snapshot else { return }
            self.googleStartedLimited = snapshot.limited
            self.applyGooglePrivacy(snapshot)
            _ = await MobileAds.shared.start()
        })
    }

    private func awaitSdkLeg(_ leg: SdkInitLeg, proof: ConsentAttempt,
                             leaf: (@MainActor () -> Bool)?,
                             timeout: Duration,
                             providerAllowed: @escaping @MainActor @Sendable () -> Bool = { true },
                             operation: @escaping @MainActor @Sendable () async -> Void) async -> Bool {
        guard consentAllowsInitialization(proof, leaf: leaf), providerAllowed() else { return false }
        let window = SdkDispatchWindow()
        let completed = await awaitWithTimeout(timeout, onTimeout: {
            window.open = false
            leg.finish(false)
        }) { [weak self] in
            guard let self, window.open, self.consentAllowsInitialization(proof, leaf: leaf),
                  providerAllowed() else { return }
            if leg.begin() {
                // The process-wide leg is marked dispatched immediately before the actual SDK call.
                await operation()
                leg.finish(true)
            } else if leg.isDispatched {
                await leg.waitForCompletion()
            }
        }
        if !completed { Self.log("Ad SDK initialization incomplete; keeping ads unavailable") }
        return leg.acknowledged && consentAllowsInitialization(proof, leaf: leaf)
    }

    // No interstitial requests or presentations. Existing callers can finish
    // normally without any ad delay if a future route calls these APIs.
    func recordFinishedRound() {}
    func showInterstitialIfDue(then completion: @escaping @MainActor () -> Void) { completion() }

    private static let logger = Logger(subsystem: "tj.tajikdictionary", category: "Ads")

    // Literal status labels only; dynamic SDK error data uses the structured
    // overload below so an error's localized description is never logged.
    static func log(_ message: StaticString) {
        #if DEBUG
        logger.info("\(message.description, privacy: .public)")
        #endif
    }

    static func logBannerFailure(_ provider: BannerProvider, domain: String, code: Int) {
        #if DEBUG
        switch provider {
        case .yandex:
            logger.error("Yandex banner failed domain=\(domain, privacy: .private) code=\(code, privacy: .public)")
        case .google:
            logger.error("AdMob banner failed domain=\(domain, privacy: .private) code=\(code, privacy: .public)")
        case .exhausted:
            break
        }
        #endif
    }
}

/// One fallback is allowed for the exact current consent proof, not for a later profile
/// or a new consent generation of the same adult.
@MainActor
final class DeferredGoogleFallback {
    private var proof: AnyObject?
    func deferFor(_ currentProof: AnyObject) { proof = currentProof }
    func pendingFor(_ currentProof: AnyObject?) -> Bool {
        guard let currentProof else { return false }
        return proof === currentProof
    }
    func takeFor(_ currentProof: AnyObject?) -> Bool {
        guard pendingFor(currentProof) else { return false }
        clear()
        return true
    }
    func clear() { proof = nil }
}

/// Main-actor process-wide SDK leg. Unknown is terminal for this process; callbacks from
/// old owner generations can acknowledge actual initialization, but cannot publish ads.
@MainActor
final class SdkInitLeg {
    private enum State { case undispatched, dispatched, acknowledged, unknown }
    private var state = State.undispatched
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var acknowledged: Bool { state == .acknowledged }
    var isDispatched: Bool { state == .dispatched }
    func begin() -> Bool {
        guard state == .undispatched else { return false }
        state = .dispatched
        return true
    }
    func finish(_ acknowledged: Bool) {
        guard state == .dispatched else { return }
        state = acknowledged ? .acknowledged : .unknown
        let completed = waiters
        waiters.removeAll()
        completed.forEach { $0.resume() }
    }
    func waitForCompletion() async {
        guard state == .dispatched else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }
}

@MainActor
private final class SdkDispatchWindow {
    var open = true
}

/// Runs `operation` but stops waiting after `timeout`; returns false on timeout.
/// The operation itself keeps running (SDK callbacks can't be cancelled); its late end is ignored.
@MainActor
func awaitWithTimeout(_ timeout: Duration, onTimeout: @escaping @MainActor @Sendable () -> Void = {},
                      _ operation: @escaping @MainActor @Sendable () async -> Void) async -> Bool {
    let gate = ResumeOnce()
    return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        Task { @MainActor in
            await operation()
            if gate.claim() { continuation.resume(returning: true) }
        }
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            if gate.claim() {
                onTimeout()
                continuation.resume(returning: false)
            }
        }
    }
}

/// Lets exactly one of two racing tasks resume a continuation. Only touched on the main actor.
private final class ResumeOnce: @unchecked Sendable {
    private var claimed = false

    func claim() -> Bool {
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

/// Tracks the last consent value passed to the provider in this process.
struct YandexConsentLatch {
    private(set) var granted = false

    mutating func apply(_ value: Bool, publish: (Bool) -> Void) {
        granted = value
        publish(value)
    }

    mutating func revoke(publish: (Bool) -> Void) {
        guard granted else { return }
        apply(false, publish: publish)
    }
}
