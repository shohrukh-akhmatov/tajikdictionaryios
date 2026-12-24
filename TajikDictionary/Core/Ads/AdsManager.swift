import Foundation
@preconcurrency import GoogleMobileAds
import Observation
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

    /// Process-local identity tied to a mounted adult receipt. All callers must recheck the
    /// exact owner/incarnation and active presentation synchronously in this predicate.
    @MainActor
    final class AdultAuthority {
        let stillCurrent: @MainActor () -> Bool
        let mayDispatch: @MainActor () -> Bool
        fileprivate var retired = false
        init(stillCurrent: @escaping @MainActor () -> Bool, mayDispatch: @escaping @MainActor () -> Bool) {
            self.stillCurrent = stillCurrent
            self.mayDispatch = mayDispatch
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

    func captureAdLoadTicket() -> AdultAuthority? {
        guard let authority = adultAuthority, admitsAdSdkStart(authority), canShowAds, !isAdsSuppressed else { return nil }
        return authority
    }

    func isAdLoadCurrent(_ ticket: AdultAuthority) -> Bool {
        current(ticket) && canShowAds && !isAdsSuppressed
    }

    func mayDispatchAdLoad(_ ticket: AdultAuthority) -> Bool {
        isAdLoadCurrent(ticket) && admitsAdSdkStart(ticket)
    }

    private func revokeAdultWork() {
        adultAuthority?.retired = true
        adultAuthority = nil
        confirmedConsent = nil
        privacyFormShowing = false
        // A physically outstanding UMP operation keeps its own identity until it returns.
        canShowAds = false
        isPrivacyOptionsRequired = false
        interstitial = nil
        deferredGoogleFallback.clear()
        interstitialLeg += 1
        isLoadingInterstitial = false
        yandexLoader = nil
    }
    /// Word detail screens on screen. While > 0 the tab banner uses the entry ad unit, so the
    /// detail screen gets its own unit without a second banner stacked on top of the tab's.
    var entryScreensVisible = 0
    /// True when the active learner profile is a child profile (no banners, no interstitials, no preloads).
    var isChildProfileActive = false {
        didSet {
            guard isChildProfileActive else { return }
            revokeAdultWork()
        }
    }
    var isAdsSuppressed = false {
        didSet {
            guard isAdsSuppressed else { return }
            interstitial = nil
            deferredGoogleFallback.clear()
            interstitialLeg += 1
            isLoadingInterstitial = false
            yandexLoader = nil
        }
    }
    var installTimestampEpoch: TimeInterval = 0
    @ObservationIgnored private var lifetimeRoundsCompleted: Int {
        get { UserDefaults.standard.integer(forKey: "ads_lifetime_rounds_v2") }
        set { UserDefaults.standard.set(max(0, newValue), forKey: "ads_lifetime_rounds_v2") }
    }
    @ObservationIgnored private var interstitialsShownToday: Int {
        get { UserDefaults.standard.integer(forKey: "ads_interstitials_today_v2") }
        set { UserDefaults.standard.set(max(0, newValue), forKey: "ads_interstitials_today_v2") }
    }
    @ObservationIgnored private var lastShownDayIndex: Int {
        get { UserDefaults.standard.object(forKey: "ads_last_day_index_v2") as? Int ?? -1 }
        set { UserDefaults.standard.set(newValue, forKey: "ads_last_day_index_v2") }
    }

    private static let sdkInitTimeout: Duration = .seconds(15)
    /// Only hit if the privacy form's callback is genuinely lost (the user may be reading it).
    private static let privacyFormTimeout: Duration = .seconds(5 * 60)

    @ObservationIgnored private let availability = AdsAvailability.shared
    @MainActor
    private final class ConsentAttempt {
        let authority: AdultAuthority
        var timedOut = false
        init(_ authority: AdultAuthority) { self.authority = authority }
    }

    @ObservationIgnored private var consentAttempt: ConsentAttempt?
    @ObservationIgnored private var confirmedConsent: ConsentAttempt?
    @ObservationIgnored private var activeSdkFlow: ConsentAttempt?
    @ObservationIgnored private let yandexInit = SdkInitLeg()
    @ObservationIgnored private let googleInit = SdkInitLeg()
    @ObservationIgnored private var privacyFormShowing = false

    // Interstitial
    @ObservationIgnored private let deferredGoogleFallback = DeferredGoogleFallback()
    @ObservationIgnored private var interstitial: LoadedInterstitial?
    @ObservationIgnored private var isLoadingInterstitial = false
    /// Bumped on every waterfall leg, so a late callback or timeout from an old leg is ignored.
    @ObservationIgnored private var interstitialLeg = 0
    @ObservationIgnored private var yandexLoader: InterstitialAdLoader?
    @ObservationIgnored private var interstitialDelegate: InterstitialDelegate?
    @ObservationIgnored private var roundsSinceInterstitial = 0
    @ObservationIgnored private var lastInterstitialAt: TimeInterval?

    private enum ReadyInterstitial {
        case yandex(YandexMobileAds.InterstitialAd)
        case admob(GoogleMobileAds.InterstitialAd)
    }

    private struct LoadedInterstitial {
        let ad: ReadyInterstitial
        let loadedAt: TimeInterval
    }

    private init() {}

    private var now: TimeInterval { AdsAvailability.monotonicNow() }

    // MARK: - Consent and SDKs

    /// Retry after a fresh mounted adult regains presentation, but never duplicate a UMP call.
    func start(authority: AdultAuthority? = nil) async {
        guard let authority, admitsAdSdkStart(authority), AdConfig.isEnabled,
              consentAttempt == nil, !privacyFormShowing else { return }
        if let proof = confirmedConsent, proof.authority === authority {
            if !canShowAds { await finishConsentFlow(proof) }
            else { loadInterstitial() } // fresh eligible foreground may resume an undispatched fallback
            return
        }
        let attempt = ConsentAttempt(authority)
        consentAttempt = attempt
        // Conservative defaults before either SDK can start.
        YandexAds.setLocationTracking(false)
        YandexAds.setUserConsent(false)

        let confirmed = await ConsentManager.gatherConsent(
            stillCurrent: { [weak self] in
                self?.consentAttempt === attempt && self?.current(authority) == true
            },
            mayPresent: { [weak self] in self?.admitsAdSdkStart(authority) == true }
        )
        guard completeConsentAttempt(attempt, confirmed: confirmed) else { return }
        await finishConsentFlow(attempt)
    }

    /// Settings → Privacy settings. A missing/error callback never counts as fresh consent.
    func presentPrivacyOptions() async {
        guard let authority = adultAuthority, admitsAdSdkStart(authority), AdConfig.isEnabled,
              consentAttempt == nil, !privacyFormShowing else { return }
        let attempt = ConsentAttempt(authority)
        consentAttempt = attempt
        confirmedConsent = nil
        privacyFormShowing = true
        canShowAds = false
        interstitial = nil
        deferredGoogleFallback.clear()
        interstitialLeg += 1
        isLoadingInterstitial = false
        yandexLoader = nil
        let watchdog = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.privacyFormTimeout) } catch { return }
            guard let self, self.consentAttempt === attempt else { return }
            attempt.timedOut = true
            // Keep the physical operation pending and ads unavailable until the exact callback.
            if self.current(authority) { self.canShowAds = false }
        }
        let confirmed = await ConsentManager.presentPrivacyOptions(stillCurrent: { [weak self] in
            self?.consentAttempt === attempt && self?.current(authority) == true
        }, mayPresent: { [weak self] in self?.admitsAdSdkStart(authority) == true })
        watchdog.cancel()
        guard completeConsentAttempt(attempt, confirmed: confirmed) else { return }
        await finishConsentFlow(attempt)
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
        guard confirmed, !attempt.timedOut, ConsentManager.canRequestAds else {
            confirmedConsent = nil
            canShowAds = false
            return false
        }
        confirmedConsent = attempt
        return true
    }

    private func consentAllowsSdk(_ proof: ConsentAttempt) -> Bool {
        guard admitsAdSdkStart(proof.authority), confirmedConsent === proof,
              !privacyFormShowing, consentAttempt == nil, ConsentManager.canRequestAds else { return false }
        return TcfConsentSignals.from().allowsStorage(consentNotRequired: ConsentManager.isConsentNotRequired)
    }

    private func finishConsentFlow(_ proof: ConsentAttempt) async {
        guard consentAllowsSdk(proof), activeSdkFlow !== proof else { return }
        activeSdkFlow = proof
        defer { if activeSdkFlow === proof { activeSdkFlow = nil } }
        applyYandexConsent()
        await initializeSDKsIfNeeded(proof)
        guard consentAllowsSdk(proof), yandexInit.acknowledged, googleInit.acknowledged else { return }
        canShowAds = true
        loadInterstitial()
    }

    /// Yandex takes one boolean, derived from UMP's TCF values (purpose 1 + Additional Consent 1033
    /// where GDPR applies). Google's SDK reads the TCF values itself.
    private func applyYandexConsent() {
        let signals = TcfConsentSignals.from()
        let allowsPersonalization = signals.allowsPersonalization(consentNotRequired: ConsentManager.isConsentNotRequired)
        let allowsYandex = signals.allowsYandex(consentNotRequired: ConsentManager.isConsentNotRequired)
        YandexAds.setUserConsent(allowsYandex && allowsPersonalization)
    }

    private func initializeSDKsIfNeeded(_ proof: ConsentAttempt) async {
        guard await awaitSdkLeg(yandexInit, proof: proof, operation: {
            let callback = ResumeOnce()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                YandexAds.initializeSDK {
                    Task { @MainActor in
                        if callback.claim() { continuation.resume() }
                    }
                }
            }
        }) else { return }
        _ = await awaitSdkLeg(googleInit, proof: proof, operation: {
            _ = await MobileAds.shared.start()
        })
    }

    private func awaitSdkLeg(_ leg: SdkInitLeg, proof: ConsentAttempt,
                             operation: @escaping @MainActor @Sendable () async -> Void) async -> Bool {
        guard consentAllowsSdk(proof) else { return false }
        let window = SdkDispatchWindow()
        let completed = await awaitWithTimeout(Self.sdkInitTimeout, onTimeout: {
            window.open = false
            leg.finish(false)
        }) { [weak self] in
            guard let self, window.open, self.consentAllowsSdk(proof) else { return }
            if leg.begin() {
                // The process-wide leg is marked dispatched immediately before the actual SDK call.
                await operation()
                leg.finish(true)
            } else if leg.isDispatched {
                await leg.waitForCompletion()
            }
        }
        if !completed { Self.log("Ad SDK initialization incomplete; keeping ads unavailable") }
        return leg.acknowledged && consentAllowsSdk(proof)
    }

    // MARK: - Interstitial

    /// Counts a finished game round and makes sure a fresh interstitial is ready for "Done".
    func recordFinishedRound() {
        lifetimeRoundsCompleted += 1
        guard captureAdLoadTicket() != nil else { return }
        roundsSinceInterstitial += 1
        loadInterstitial()
    }

    /// Shows an interstitial if one is due and loaded, then calls `completion` once it is closed
    /// (or right away when nothing is shown).
    func showInterstitialIfDue(then completion: @escaping @MainActor () -> Void) {
        let now = self.now
        let wallNow = Date().timeIntervalSince1970
        let dayIndex = Int(wallNow / 86_400)
        if lastShownDayIndex != dayIndex { interstitialsShownToday = 0 }
        let daysSinceInstall = installTimestampEpoch > 0 ? max(0, Int((wallNow - installTimestampEpoch) / 86_400)) : AdConfig.newUserGraceDays

        guard let authority = captureAdLoadTicket(),
              interstitialDelegate == nil,
              let loaded = interstitial,
              InterstitialPacing.isFresh(loadedAt: loaded.loadedAt, now: now),
              InterstitialPacing.isDue(
                  roundsSinceLast: roundsSinceInterstitial,
                  lastShownAt: lastInterstitialAt,
                  now: now,
                  daysSinceInstall: daysSinceInstall,
                  lifetimeRounds: lifetimeRoundsCompleted,
                  interstitialsShownToday: interstitialsShownToday,
                  adsSuppressed: isAdsSuppressed
              ),
              let presenter = UIApplication.topViewController() else {
            completion()
            return
        }
        let delegate = InterstitialDelegate { [weak self] in
            guard let self else { return }
            self.interstitialDelegate = nil
            if self.current(authority) {
                self.loadInterstitial()
                completion()
            }
        }
        interstitialDelegate = delegate
        interstitial = nil
        roundsSinceInterstitial = 0
        lastInterstitialAt = now
        lastShownDayIndex = dayIndex
        interstitialsShownToday += 1
        switch loaded.ad {
        case .yandex(let ad):
            ad.delegate = delegate
            ad.show(from: presenter)
        case .admob(let ad):
            ad.fullScreenContentDelegate = delegate
            ad.present(from: presenter)
        }
    }

    /// Preloads the next interstitial: Yandex first (unless its breaker is open or unit is empty), then AdMob.
    private func loadInterstitial() {
        guard captureAdLoadTicket() != nil, !isLoadingInterstitial else { return }
        if let interstitial, InterstitialPacing.isFresh(loadedAt: interstitial.loadedAt, now: now) { return }
        interstitial = nil
        guard availability.isOnline, availability.shouldTryAds else { return }
        let hasYandex = !AdConfig.interstitial.yandex.isEmpty
        let hasGoogle = !AdConfig.interstitial.admob.isEmpty
        guard hasYandex || hasGoogle else { return }
        isLoadingInterstitial = true
        if hasGoogle && deferredGoogleFallback.pendingFor(confirmedConsent) {
            loadGoogleInterstitial()
        } else if hasYandex && availability.shouldTryYandex {
            loadYandexInterstitial()
        } else if hasGoogle {
            loadGoogleInterstitial()
        } else {
            isLoadingInterstitial = false
        }
    }

    private func loadYandexInterstitial() {
        guard let authority = captureAdLoadTicket() else {
            isLoadingInterstitial = false
            return
        }
        interstitialLeg += 1
        let leg = interstitialLeg
        // Yandex Mobile Ads 8.x: the loader has no delegate; it reports through the completion.
        let loader = InterstitialAdLoader()
        yandexLoader = loader
        loader.loadAd(with: AdRequest(adUnitID: AdConfig.interstitial.yandex)) { [weak self] result in
            guard let self, self.isAdLoadCurrent(authority) else { return }
            switch result {
            case .success(let ad):
                self.yandexInterstitialLoaded(ad, leg: leg)
            case .failure(let error):
                self.yandexInterstitialFailed(error.localizedDescription, leg: leg)
            }
        }
        scheduleLegTimeout(leg: leg) { [weak self] in
            guard let self, self.isAdLoadCurrent(authority) else { return }
            self.yandexInterstitialFailed("timed out", leg: leg)
        }
    }

    private func yandexInterstitialLoaded(_ ad: YandexMobileAds.InterstitialAd, leg: Int) {
        guard leg == interstitialLeg, isLoadingInterstitial else { return }
        availability.recordYandexSuccess()
        finishInterstitialLoad(.yandex(ad))
    }

    private func yandexInterstitialFailed(_ message: String, leg: Int) {
        guard leg == interstitialLeg, isLoadingInterstitial else { return }
        Self.log("Yandex interstitial failed, trying AdMob: \(message)")
        // Retire the exact failed leg first. A late success/duplicate failure is ignored.
        interstitialLeg += 1
        isLoadingInterstitial = false
        yandexLoader = nil
        availability.recordYandexFailure(isOnline: availability.isOnline)
        if !AdConfig.interstitial.admob.isEmpty, let proof = confirmedConsent,
           current(proof.authority) {
            deferredGoogleFallback.deferFor(proof)
            // Rechecks foreground and ad availability; if denied, retain one undispatched fallback.
            loadInterstitial()
        }
    }

    private func loadGoogleInterstitial() {
        guard let authority = captureAdLoadTicket() else {
            isLoadingInterstitial = false
            return // keep the current deferred fallback until actual admission
        }
        guard !AdConfig.interstitial.admob.isEmpty else {
            interstitialLeg += 1
            isLoadingInterstitial = false
            return
        }
        _ = deferredGoogleFallback.takeFor(confirmedConsent)
        interstitialLeg += 1
        let leg = interstitialLeg
        GoogleMobileAds.InterstitialAd.load(with: AdConfig.interstitial.admob, request: Request()) { [weak self] ad, error in
            let message = error?.localizedDescription ?? "no ad"
            Task { @MainActor [weak self] in
                guard let self, self.isAdLoadCurrent(authority) else { return }
                if let ad {
                    self.googleInterstitialLoaded(ad, leg: leg)
                } else {
                    self.googleInterstitialFailed(message, leg: leg)
                }
            }
        }
        scheduleLegTimeout(leg: leg) { [weak self] in
            guard let self, self.isAdLoadCurrent(authority) else { return }
            self.googleInterstitialFailed("timed out", leg: leg)
        }
    }

    private func googleInterstitialLoaded(_ ad: GoogleMobileAds.InterstitialAd, leg: Int) {
        guard leg == interstitialLeg, isLoadingInterstitial else { return }
        availability.recordAdsSuccess()
        finishInterstitialLoad(.admob(ad))
    }

    private func googleInterstitialFailed(_ message: String, leg: Int) {
        guard leg == interstitialLeg, isLoadingInterstitial else { return }
        Self.log("AdMob interstitial failed: \(message)")
        availability.recordAdsFailure(isOnline: availability.isOnline)
        interstitialLeg += 1
        isLoadingInterstitial = false
    }

    private func finishInterstitialLoad(_ ad: ReadyInterstitial) {
        interstitialLeg += 1
        isLoadingInterstitial = false
        interstitial = LoadedInterstitial(ad: ad, loadedAt: now)
    }

    private func scheduleLegTimeout(leg: Int, onTimeout: @escaping @MainActor () -> Void) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: InterstitialPacing.legTimeout)
            guard let self, self.interstitialLeg == leg, self.isLoadingInterstitial else { return }
            onTimeout()
        }
    }

    static func log(_ message: String) {
        #if DEBUG
        print("Ads: \(message)")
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

/// Bridges Yandex and AdMob interstitial callbacks to a single "closed" closure.
@MainActor
private final class InterstitialDelegate: NSObject, InterstitialAdDelegate, FullScreenContentDelegate {
    private let onFinish: () -> Void
    private var finished = false

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinish()
    }

    // Yandex (8.x delegate surface)
    func interstitialAdDidShow(_ interstitialAd: YandexMobileAds.InterstitialAd) {}

    func interstitialAdDidDismiss(_ interstitialAd: YandexMobileAds.InterstitialAd) {
        finish()
    }

    func interstitialAdDidClick(_ interstitialAd: YandexMobileAds.InterstitialAd) {}

    func interstitialAd(_ interstitialAd: YandexMobileAds.InterstitialAd, didTrackImpression impressionData: (any YandexMobileAds.ImpressionData)?) {}

    func interstitialAd(_ interstitialAd: YandexMobileAds.InterstitialAd, didFailToShow error: Error) {
        finish()
    }

    // AdMob
    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        finish()
    }

    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        finish()
    }
}

// Google's ObjC ad objects are main-thread-only in practice and this app only touches them on
// the main actor. Marking them unchecked Sendable lets the SDK's completion handlers hop to the
// main actor under Swift 6 strict concurrency without a false-positive data-race diagnostic.
extension GoogleMobileAds.InterstitialAd: @retroactive @unchecked Sendable {}
