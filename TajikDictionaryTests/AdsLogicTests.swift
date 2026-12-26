import CoreGraphics
import XCTest
@testable import TajikDictionary

/// Mirrors the Android app's AdsAvailabilityTest, BannerWaterfallReducerTest,
/// TcfConsentSignalsTest and InterstitialPacingTest, so both platforms follow the same rules.
@MainActor
final class AdsAvailabilityTests: XCTestCase {
    // XCTest creates a new instance per test, so every test starts with a fresh breaker.
    private var clock: TimeInterval = 1_000
    private lazy var availability = AdsAvailability(now: { [unowned self] in self.clock }, monitorNetwork: false)

    func testFreshStateTriesEverything() {
        XCTAssertTrue(availability.shouldTryYandex)
        XCTAssertTrue(availability.shouldTryAds)
    }

    func testFirstYandexFailureRetriesAfterTenSeconds() {
        availability.recordYandexFailure()
        XCTAssertFalse(availability.shouldTryYandex)
        clock += AdsAvailability.yandexBackoffRetry - 1
        XCTAssertFalse(availability.shouldTryYandex)
        clock += 1
        XCTAssertTrue(availability.shouldTryYandex)
    }

    func testYandexBackoffEscalatesAndCaps() {
        availability.recordYandexFailure()
        availability.recordYandexFailure()
        clock += AdsAvailability.yandexBackoffFirst - 1
        XCTAssertFalse(availability.shouldTryYandex)
        clock += 1
        XCTAssertTrue(availability.shouldTryYandex)

        availability.recordYandexFailure()
        clock += AdsAvailability.yandexBackoffMax - 1
        XCTAssertFalse(availability.shouldTryYandex)
        clock += 1
        XCTAssertTrue(availability.shouldTryYandex)

        availability.recordYandexFailure()
        clock += AdsAvailability.yandexBackoffMax - 1
        XCTAssertFalse(availability.shouldTryYandex, "stays at the longest back-off")
    }

    func testYandexSuccessResetsEscalation() {
        availability.recordYandexFailure()
        availability.recordYandexFailure()
        availability.recordYandexSuccess()
        XCTAssertTrue(availability.shouldTryYandex)
        availability.recordYandexFailure()
        clock += AdsAvailability.yandexBackoffRetry
        XCTAssertTrue(availability.shouldTryYandex, "back to the short retry")
    }

    func testGoogleSymmetricBackoffAndLatestSuccessfulProvider() {
        availability.recordSuccess(.google)
        XCTAssertEqual(availability.preferredProvider, .google)
        availability.recordFailure(.google)
        XCTAssertFalse(availability.shouldTryGoogle)
        XCTAssertTrue(availability.shouldTryYandex)
        clock += AdsAvailability.yandexBackoffRetry
        XCTAssertTrue(availability.shouldTryGoogle)
        availability.recordFailure(.google)
        availability.recordSuccess(.yandex)
        XCTAssertEqual(availability.preferredProvider, .yandex)
        XCTAssertFalse(availability.shouldTryGoogle, "other network success cannot clear an independent breaker")
        clock += AdsAvailability.yandexBackoffFirst
        XCTAssertTrue(availability.shouldTryGoogle)
        availability.recordFailure(.google)
        clock += AdsAvailability.yandexBackoffMax - 1
        XCTAssertFalse(availability.shouldTryGoogle)
        clock += 1
        XCTAssertTrue(availability.shouldTryGoogle)
        availability.recordSuccess(.google)
        availability.recordFailure(.google)
        clock += AdsAvailability.yandexBackoffRetry
        XCTAssertTrue(availability.shouldTryGoogle)
    }

    func testOfflineFailuresDoNotChangeAnyProviderOrGlobalBreaker() {
        availability.recordFailure(.google, isOnline: false)
        availability.recordFailure(.yandex, isOnline: false)
        for _ in 0..<3 { availability.recordAdsFailure(isOnline: false) }
        XCTAssertTrue(availability.shouldTryGoogle)
        XCTAssertTrue(availability.shouldTryYandex)
        XCTAssertTrue(availability.shouldTryAds)
        XCTAssertEqual(availability.preferredProvider, .yandex)
    }

    func testYandexFailuresDoNotCloseAdsBreaker() {
        for _ in 0..<10 { availability.recordYandexFailure() }
        XCTAssertTrue(availability.shouldTryAds)
    }

    func testAdsBreakerOpensAfterThreeFailuresForSixHours() {
        availability.recordAdsFailure()
        availability.recordAdsFailure()
        XCTAssertTrue(availability.shouldTryAds)
        availability.recordAdsFailure()
        XCTAssertFalse(availability.shouldTryAds)
        clock += AdsAvailability.adsCooldown - 1
        XCTAssertFalse(availability.shouldTryAds)
        clock += 1
        XCTAssertTrue(availability.shouldTryAds)
    }

    func testAdsSuccessResetsFailureCount() {
        availability.recordAdsFailure()
        availability.recordAdsFailure()
        availability.recordAdsSuccess()
        availability.recordAdsFailure()
        availability.recordAdsFailure()
        XCTAssertTrue(availability.shouldTryAds)
    }

    func testYandexSuccessAlsoResetsAdsFailures() {
        availability.recordAdsFailure()
        availability.recordAdsFailure()
        availability.recordYandexSuccess()
        availability.recordAdsFailure()
        XCTAssertTrue(availability.shouldTryAds)
    }
}

final class BannerWaterfallTests: XCTestCase {
    private func reduce(_ state: BannerWaterfallState, _ event: BannerWaterfallEvent,
                        fallbackEligible: Bool = true) -> BannerWaterfallState {
        BannerWaterfall.reduce(state, event, fallbackEligible: fallbackEligible)
    }

    func testStartsAtPreferredHealthyProviderOrOtherOrNeither() {
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: true).provider, .yandex)
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: false).provider, .google)
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: true, preferred: .google).provider, .google)
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: true, tryGoogle: false, preferred: .google).provider, .yandex)
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: false, tryGoogle: false).provider, .exhausted)
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: true, hasYandexUnit: false).provider, .google)
    }

    func testBothProviderOrdersAndNoRepeatAfterFailures() {
        for preferred in [BannerProvider.yandex, .google] {
            let first = BannerWaterfallState.initial(tryYandex: true, preferred: preferred)
            let second = reduce(first, preferred == .yandex ? .yandexFailed(attemptId: 0) : .googleTimedOut(attemptId: 0))
            XCTAssertNotEqual(second.provider, first.provider)
            XCTAssertEqual(second.attemptId, 1)
            XCTAssertNil(second.fallback)
            XCTAssertEqual(second.failedProviders, [first.provider])
            let exhausted = reduce(second, second.provider == .yandex ? .yandexTimedOut(attemptId: 1) : .googleFailed(attemptId: 1))
            XCTAssertEqual(exhausted.provider, .exhausted)
            XCTAssertTrue(exhausted.exhaustedAfterAllConfiguredFailures(hasYandexUnit: true, hasGoogleUnit: true))
            XCTAssertEqual(reduce(exhausted, .yandexLoaded(attemptId: 2)), exhausted)
        }
    }

    func testNoCreditForSkippedProviderOrCooldownFallback() {
        let first = BannerWaterfallState.initial(tryYandex: true)
        let second = reduce(first, .yandexSkipped(attemptId: 0))
        XCTAssertEqual(second.provider, .google)
        let exhausted = reduce(second, .googleFailed(attemptId: 1))
        XCTAssertFalse(exhausted.exhaustedAfterAllConfiguredFailures(hasYandexUnit: true, hasGoogleUnit: true))
        let cooldown = reduce(first, .yandexFailed(attemptId: 0), fallbackEligible: false)
        XCTAssertEqual(cooldown.provider, .exhausted)
        XCTAssertFalse(cooldown.exhaustedAfterAllConfiguredFailures(hasYandexUnit: true, hasGoogleUnit: true))
        let only = BannerWaterfallState.initial(tryYandex: true, hasGoogleUnit: false)
        let onlyFailure = reduce(only, .yandexTimedOut(attemptId: 0))
        XCTAssertTrue(onlyFailure.exhaustedAfterAllConfiguredFailures(hasYandexUnit: true, hasGoogleUnit: false))
    }

    func testLateCallbacksWrongProviderAndTimeoutAfterLoadAreIgnored() {
        let first = BannerWaterfallState.initial(tryYandex: true, preferred: .google)
        XCTAssertEqual(reduce(first, .yandexLoaded(attemptId: 0)), first)
        let second = reduce(first, .googleFailed(attemptId: 0))
        XCTAssertEqual(reduce(second, .googleLoaded(attemptId: 0)), second)
        XCTAssertEqual(reduce(second, .yandexFailed(attemptId: 0)), second)
        let loaded = reduce(second, .yandexLoaded(attemptId: 1))
        XCTAssertTrue(loaded.loaded)
        XCTAssertEqual(reduce(loaded, .yandexTimedOut(attemptId: 1)), loaded)
        XCTAssertEqual(reduce(loaded, .yandexFailed(attemptId: 1)), loaded)
    }

    func testUnhealthyOtherCanBecomeEligibleBeforeActualFallback() {
        let first = BannerWaterfallState.initial(tryYandex: false, preferred: .yandex)
        XCTAssertEqual(first.provider, .google)
        let second = reduce(first, .googleFailed(attemptId: 0), fallbackEligible: true)
        XCTAssertEqual(second.provider, .yandex)
        XCTAssertEqual(second.attemptId, 1)
    }
}

final class TcfConsentSignalsTests: XCTestCase {
    private let allPurposes = String(repeating: "1", count: 11)

    func testNativeTrackingPromptPrecedesOnlyUnrestrictedConsentFlow() {
        func native(_ gdpr: Int?, gpp: Bool = false, required: Bool = true,
                    noPrivacyOptions: Bool = true) -> Bool {
            ConsentManager.prefersNativeTrackingPrompt(
                consentRequired: required, privacyOptionsNotRequired: noPrivacyOptions,
                signals: TcfConsentSignals(gdprApplies: gdpr, purposeConsents: nil,
                                           additionalConsent: nil, hasGppSignal: gpp))
        }
        XCTAssertTrue(native(0))
        XCTAssertFalse(native(nil))
        XCTAssertFalse(native(-1))
        XCTAssertFalse(native(1))
        XCTAssertFalse(native(0, gpp: true))
        XCTAssertFalse(native(0, required: false))
        XCTAssertFalse(native(0, noPrivacyOptions: false))
    }

    func testOutsideGdprAllowsEverything() {
        let signals = TcfConsentSignals(gdprApplies: 0, purposeConsents: nil, additionalConsent: nil)
        XCTAssertTrue(signals.allowsStorage(consentNotRequired: true))
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: true))
        XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: true))
        XCTAssertTrue(signals.allowsStorage(consentNotRequired: false))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false, privacyOptionsNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false, privacyOptionsNotRequired: false))
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: false, privacyOptionsNotRequired: true))
        XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: false, privacyOptionsNotRequired: true))
        XCTAssertTrue(AdsManager.mayRequestTrackingAuthorization(
            signals: signals,
            consentNotRequired: false,
            privacyOptionsNotRequired: true
        ))
    }

    func testOutsideGdprWithGppSignalFailsClosed() throws {
        let suite = "TcfGppSignalTest-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0, forKey: "IABTCF_gdprApplies")

        for (key, value) in [
            ("IABGPP_HDR_GppString", "DBABMA~CPXxRfA"),
            ("IABGPP_HDR_GppString", 123),
            ("IABGPP_GppSID", "7"),
            ("IABGPP_GppSID", true),
        ] as [(String, Any)] {
            defaults.removeObject(forKey: "IABGPP_HDR_GppString")
            defaults.removeObject(forKey: "IABGPP_GppSID")
            defaults.set(value, forKey: key)
            let signals = TcfConsentSignals.from(defaults)
            XCTAssertTrue(signals.hasGppSignal)
            // UMP consentStatus.notRequired is not permission to ignore a
            // present/malformed GPP signal, including outside GDPR.
            XCTAssertTrue(signals.allowsStorage(consentNotRequired: true))
            XCTAssertFalse(signals.allowsYandex(consentNotRequired: true, privacyOptionsNotRequired: true))
            XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: true, privacyOptionsNotRequired: true))
            XCTAssertFalse(AdsManager.mayRequestTrackingAuthorization(
                signals: signals, consentNotRequired: true, privacyOptionsNotRequired: true
            ))
            XCTAssertFalse(signals.allowsYandex(consentNotRequired: false, privacyOptionsNotRequired: true))
            XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false, privacyOptionsNotRequired: true))
            XCTAssertFalse(AdsManager.mayRequestTrackingAuthorization(
                signals: signals,
                consentNotRequired: false,
                privacyOptionsNotRequired: true
            ))
        }

        defaults.removeObject(forKey: "IABGPP_HDR_GppString")
        defaults.removeObject(forKey: "IABGPP_GppSID")
        defaults.set("   ", forKey: "IABGPP_HDR_GppString")
        let blankGpp = TcfConsentSignals.from(defaults)
        XCTAssertFalse(blankGpp.hasGppSignal)
        XCTAssertTrue(blankGpp.allowsYandex(consentNotRequired: false, privacyOptionsNotRequired: true))
        XCTAssertTrue(blankGpp.allowsPersonalization(consentNotRequired: false, privacyOptionsNotRequired: true))
    }

    func testKnownRequiredPrivacyOptionsCannotBeOverriddenByUmpNotRequired() {
        for gdpr in [Int?.none, 0] {
            let signals = TcfConsentSignals(gdprApplies: gdpr, purposeConsents: nil, additionalConsent: nil)
            // Keep the ordinary Google request path; only unrestricted use is denied.
            XCTAssertTrue(signals.allowsStorage(consentNotRequired: true))
            XCTAssertFalse(signals.allowsYandex(consentNotRequired: true, privacyOptionsRequired: true))
            XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: true, privacyOptionsRequired: true))
            XCTAssertFalse(AdsManager.mayRequestTrackingAuthorization(
                signals: signals, consentNotRequired: true, privacyOptionsRequired: true
            ))
            XCTAssertTrue(signals.allowsYandex(consentNotRequired: true, privacyOptionsNotRequired: true))
            XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: true, privacyOptionsNotRequired: true))
        }
    }

    func testUnknownGdprWithGppDoesNotBecomeUnrestricted() {
        let signals = TcfConsentSignals(gdprApplies: nil, purposeConsents: nil, additionalConsent: nil, hasGppSignal: true)
        XCTAssertTrue(signals.allowsStorage(consentNotRequired: true))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: true))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: true))
        XCTAssertFalse(AdsManager.mayRequestTrackingAuthorization(signals: signals, consentNotRequired: true))
    }

    func testUnknownGdprFollowsUmpStatus() {
        let signals = TcfConsentSignals(gdprApplies: nil, purposeConsents: nil, additionalConsent: nil)
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false, privacyOptionsNotRequired: true))
        XCTAssertFalse(signals.allowsStorage(consentNotRequired: false))
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: true))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false, privacyOptionsNotRequired: true))
        XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: true))
    }

    func testGdprFullConsentWithYandexInAdditionalConsent() {
        let signals = TcfConsentSignals(gdprApplies: 1, purposeConsents: allPurposes, additionalConsent: "2~89.1033.2211~dv.")
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: false))
        XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: false))
    }

    func testGdprWithoutYandexAdditionalConsentBlocksYandexOnly() {
        let signals = TcfConsentSignals(gdprApplies: 1, purposeConsents: allPurposes, additionalConsent: "2~89.2211~dv.1033")
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false), "1033 only in the disclosed list")
        XCTAssertTrue(signals.allowsStorage(consentNotRequired: false))
    }

    func testGdprWithoutPurposeOneBlocksEverything() {
        let signals = TcfConsentSignals(gdprApplies: 1, purposeConsents: "0111111111", additionalConsent: "2~1033~dv.")
        XCTAssertFalse(signals.allowsStorage(consentNotRequired: false))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
    }

    func testGdprStorageOnlyIsNonPersonalized() {
        let signals = TcfConsentSignals(gdprApplies: 1, purposeConsents: "1100000000", additionalConsent: "2~1033~dv.")
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
    }

    func testMalformedAndContradictoryGdprNeverGrant() {
        for value in [-1, 2, Int.max] {
            let s = TcfConsentSignals(gdprApplies: value, purposeConsents: allPurposes, additionalConsent: "2~1033~dv.")
            XCTAssertFalse(s.allowsStorage(consentNotRequired: true))
            XCTAssertFalse(s.allowsPersonalization(consentNotRequired: true))
            XCTAssertFalse(s.allowsYandex(consentNotRequired: true))
        }
        let conflict = TcfConsentSignals(gdprApplies: 1, purposeConsents: allPurposes, additionalConsent: "1~1033")
        XCTAssertFalse(conflict.allowsStorage(consentNotRequired: true))
        XCTAssertFalse(conflict.allowsPersonalization(consentNotRequired: true))
        XCTAssertFalse(conflict.allowsYandex(consentNotRequired: true))
    }

    func testMalformedStoredGdprDoesNotBecomeAbsent() throws {
        let suite = "TcfMalformedGdprTest"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(TcfConsentSignals.from(defaults).gdprApplies)
        for value in ["0", true, 0.5, 2] as [Any] {
            defaults.set(value, forKey: "IABTCF_gdprApplies")
            XCTAssertEqual(TcfConsentSignals.from(defaults).gdprApplies, -1)
            XCTAssertFalse(TcfConsentSignals.from(defaults).allowsStorage(consentNotRequired: true))
        }
    }

    func testStoredConsentStringsDoNotCoerceNumbers() throws {
        let suite = "TcfMalformedConsentStringsTest"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1, forKey: "IABTCF_gdprApplies")
        defaults.set(1011, forKey: "IABTCF_PurposeConsents")
        defaults.set("1~1033", forKey: "IABTCF_AddtlConsent")
        let signals = TcfConsentSignals.from(defaults)
        XCTAssertNil(signals.purposeConsents)
        XCTAssertFalse(signals.allowsStorage(consentNotRequired: false))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false))
        defaults.set("1011", forKey: "IABTCF_PurposeConsents")
        defaults.set(1033, forKey: "IABTCF_AddtlConsent")
        XCTAssertNil(TcfConsentSignals.from(defaults).additionalConsent)
        XCTAssertFalse(TcfConsentSignals.from(defaults).allowsYandex(consentNotRequired: false))
    }

    func testMalformedPurposeBitsAndAdditionalConsentFailClosed() {
        for bits in ["1x11", "1 11", "1011x", "１011"] {
            let s = TcfConsentSignals(gdprApplies: 1, purposeConsents: bits, additionalConsent: "1~1033")
            XCTAssertFalse(s.allowsStorage(consentNotRequired: false))
            XCTAssertFalse(s.allowsPersonalization(consentNotRequired: false))
            XCTAssertFalse(s.allowsYandex(consentNotRequired: false))
        }
        for ac in ["1~1033", "2~1033~dv", "2~1033~dv.", "2~7.1033~dv.9"] {
            XCTAssertTrue(TcfConsentSignals(gdprApplies: 1, purposeConsents: allPurposes, additionalConsent: ac).allowsYandex(consentNotRequired: false))
        }
        for ac in ["3~1033", "2~1033", "2~.1033~dv.", "1~1033.0", "1~+1033", "2~1033~dv.9.", "2~1033~dv.~extra", "1~1033.2147483648", "2~~dv.1033"] {
            XCTAssertFalse(TcfConsentSignals(gdprApplies: 1, purposeConsents: allPurposes, additionalConsent: ac).allowsYandex(consentNotRequired: false))
        }
    }

    func testGoogleLimitedRequiresExplicitFreshGdprStorageDenialAndTc() {
        // Structural fixture only, not a valid CMP disclosure or serving authorization.
        let denied = TcfConsentSignals(gdprApplies: 1, purposeConsents: "0100000000", additionalConsent: "2~1033~dv.")
        XCTAssertTrue(denied.allowsGoogleLimited(consentObtained: true, tcString: "Cabc-def_012.Qt"))
        XCTAssertFalse(denied.allowsStorage(consentNotRequired: false))
        XCTAssertFalse(denied.allowsPersonalization(consentNotRequired: false))
        XCTAssertFalse(denied.allowsYandex(consentNotRequired: false))
        XCTAssertFalse(denied.allowsGoogleLimited(consentObtained: false, tcString: "Cabc"))
        for tc in [nil, "", "invalid", "Cabc.", "C abc", "Cabc~foo"] as [String?] {
            XCTAssertFalse(denied.allowsGoogleLimited(consentObtained: true, tcString: tc))
        }
        for value in [nil, -1, 0, 2] as [Int?] {
            let s = TcfConsentSignals(gdprApplies: value, purposeConsents: "0100", additionalConsent: nil)
            XCTAssertFalse(s.allowsGoogleLimited(consentObtained: true, tcString: "Cabc"))
        }
        for purposes in [nil, "", "1", "0x11", "1xxx", "1100"] as [String?] {
            let s = TcfConsentSignals(gdprApplies: 1, purposeConsents: purposes, additionalConsent: nil)
            XCTAssertFalse(s.allowsGoogleLimited(consentObtained: true, tcString: "Cabc"))
        }
    }

    func testReadsUmpValuesFromUserDefaults() throws {
        let suite = "TcfConsentSignalsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1, forKey: "IABTCF_gdprApplies")
        defaults.set("1011", forKey: "IABTCF_PurposeConsents")
        defaults.set("2~1033~dv.", forKey: "IABTCF_AddtlConsent")
        XCTAssertEqual(
            TcfConsentSignals.from(defaults),
            TcfConsentSignals(gdprApplies: 1, purposeConsents: "1011", additionalConsent: "2~1033~dv.")
        )
    }
}

final class InterstitialPacingTests: XCTestCase {
    func testNeedsEnoughRounds() {
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: AdConfig.roundsBetweenInterstitials - 1, lastShownAt: nil, now: 0))
        XCTAssertTrue(InterstitialPacing.isDue(roundsSinceLast: AdConfig.roundsBetweenInterstitials, lastShownAt: nil, now: 0))
    }

    func testRespectsMinimumGap() {
        let rounds = AdConfig.roundsBetweenInterstitials
        let gap = AdConfig.minSecondsBetweenInterstitials
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: 100, now: 100 + gap - 1))
        XCTAssertTrue(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: 100, now: 100 + gap))
    }

    func testLoadedAdGoesStaleAfter55Minutes() {
        XCTAssertTrue(InterstitialPacing.isFresh(loadedAt: 0, now: 55 * 60 - 1))
        XCTAssertFalse(InterstitialPacing.isFresh(loadedAt: 0, now: 55 * 60))
    }
}

final class AppLanguageTests: XCTestCase {
    func testEnglishSystemLanguageDefaultsToEnglish() {
        XCTAssertEqual(AppLanguage.resolveDefault(languageTag: "en"), .english)
        XCTAssertEqual(AppLanguage.resolveDefault(languageTag: "en-US"), .english)
        XCTAssertEqual(AppLanguage.defaultLanguage(from: ["en-GB", "ru-RU"]), .english)
    }

    func testNonEnglishSystemLanguageDefaultsToRussian() {
        for tag in ["ru", "ru-RU", "tg", "tg-TJ", "uz", "de", "fr", "", nil] {
            XCTAssertEqual(AppLanguage.resolveDefault(languageTag: tag), .russian)
        }
        XCTAssertEqual(AppLanguage.defaultLanguage(from: ["tg-TJ", "en-US"]), .russian)
    }
}

@MainActor
final class AdultAdsAdmissionTests: XCTestCase {
    func testUnknownChildAndRetiredAuthorityAreDenied() {
        let manager = AdsManager.shared
        let oldChild = manager.isChildProfileActive
        let unknown = AdsManager.AdultAuthority { false }
        let first = AdsManager.AdultAuthority { true }
        let replacement = AdsManager.AdultAuthority { true }
        defer {
            manager.releaseAdultAuthority(first)
            manager.releaseAdultAuthority(replacement)
            manager.isChildProfileActive = oldChild
        }
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(unknown)
        XCTAssertFalse(manager.admitsAdSdkStart(unknown))
        manager.bindAdultAuthority(first)
        XCTAssertTrue(manager.admitsAdSdkStart(first))
        manager.isChildProfileActive = true
        XCTAssertFalse(manager.admitsAdSdkStart(first))
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(first)
        XCTAssertFalse(manager.admitsAdSdkStart(first))
        manager.bindAdultAuthority(replacement)
        XCTAssertTrue(manager.admitsAdSdkStart(replacement))
        manager.releaseAdultAuthority(first)
        XCTAssertTrue(manager.admitsAdSdkStart(replacement))
    }

    func testStaleBindCannotRevokeCurrentAdultAndFocusIsNotIdentity() {
        let manager = AdsManager.shared
        let oldChild = manager.isChildProfileActive
        var firstCurrent = true
        var focused = true
        let a = AdsManager.AdultAuthority { firstCurrent }
        let b = AdsManager.AdultAuthority(stillCurrent: { true }, mayDispatch: { focused })
        let unknown = AdsManager.AdultAuthority { false }
        defer {
            manager.releaseAdultAuthority(a)
            manager.releaseAdultAuthority(b)
            manager.isChildProfileActive = oldChild
        }
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(a)
        firstCurrent = false
        manager.bindAdultAuthority(b)
        manager.bindAdultAuthority(a)
        manager.bindAdultAuthority(unknown)
        XCTAssertTrue(manager.admitsAdSdkStart(b))
        focused = false
        XCTAssertFalse(manager.admitsAdSdkStart(b))
        focused = true
        XCTAssertTrue(manager.admitsAdSdkStart(b))
    }

    func testInitialStartupCanBeDeniedWithoutRemovingExplicitPrivacyAuthority() {
        let manager = AdsManager.shared
        let oldChild = manager.isChildProfileActive
        var browse = true
        var visible = true
        let owner = AdsManager.AdultAuthority(stillCurrent: { true },
            mayDispatch: { visible }, mayStart: { browse })
        defer {
            manager.releaseAdultAuthority(owner)
            manager.isChildProfileActive = oldChild
        }
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(owner)
        XCTAssertTrue(manager.admitsInitialAdStartup(owner))
        browse = false
        XCTAssertFalse(manager.admitsInitialAdStartup(owner))
        XCTAssertTrue(manager.admitsAdSdkStart(owner), "explicit privacy action retains its distinct gate")
        visible = false
        XCTAssertFalse(manager.admitsAdSdkStart(owner))
        browse = true
        XCTAssertFalse(manager.admitsInitialAdStartup(owner))
        visible = true
        XCTAssertTrue(manager.admitsInitialAdStartup(owner))
        manager.releaseAdultAuthority(owner)
        XCTAssertFalse(manager.admitsInitialAdStartup(owner))
    }

    func testActualEligibleLeafCanAdmitStartupOutsideDictionaryButNotStaleOwner() {
        let manager = AdsManager.shared
        let oldChild = manager.isChildProfileActive
        var foreground = true
        var leaf = true
        let owner = AdsManager.AdultAuthority(stillCurrent: { true },
            mayDispatch: { foreground }, mayStart: { false })
        defer {
            manager.releaseAdultAuthority(owner)
            manager.isChildProfileActive = oldChild
        }
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(owner)
        XCTAssertFalse(manager.admitsInitialAdStartup(owner))
        XCTAssertTrue(manager.admitsStartup(owner, leaf: { leaf }))
        leaf = false
        XCTAssertFalse(manager.admitsStartup(owner, leaf: { leaf }))
        leaf = true
        foreground = false
        XCTAssertFalse(manager.admitsStartup(owner, leaf: { leaf }))
        foreground = true
        manager.releaseAdultAuthority(owner)
        XCTAssertFalse(manager.admitsStartup(owner, leaf: { leaf }))
    }

    func testPendingFallbackIsExactProofScopedAndTakenOnlyOnce() {
        let fallback = DeferredGoogleFallback()
        let original = NSObject()
        let newConsent = NSObject()
        fallback.deferFor(original)
        XCTAssertTrue(fallback.pendingFor(original))
        XCTAssertFalse(fallback.pendingFor(nil))
        XCTAssertFalse(fallback.takeFor(newConsent))
        XCTAssertTrue(fallback.pendingFor(original))
        XCTAssertTrue(fallback.takeFor(original))
        XCTAssertFalse(fallback.takeFor(original))
        fallback.deferFor(original)
        fallback.clear()
        XCTAssertFalse(fallback.pendingFor(original))
    }

    func testSDKLegDoesNotRetryUnknownOrAcceptLateAcknowledgement() {
        let unknown = SdkInitLeg()
        XCTAssertFalse(unknown.isDispatched)
        XCTAssertTrue(unknown.begin())
        XCTAssertTrue(unknown.isDispatched)
        unknown.finish(false)
        unknown.finish(true)
        XCTAssertFalse(unknown.acknowledged)
        XCTAssertFalse(unknown.begin())
        let other = SdkInitLeg()
        XCTAssertTrue(other.begin())
        other.finish(true)
        other.finish(false)
        XCTAssertTrue(other.acknowledged)
        XCTAssertFalse(other.begin())
    }

    func testPredicateMustStillBeTrueAtAdmission() {
        let manager = AdsManager.shared
        let oldChild = manager.isChildProfileActive
        var current = true
        let owner = AdsManager.AdultAuthority { current }
        defer {
            manager.releaseAdultAuthority(owner)
            manager.isChildProfileActive = oldChild
        }
        manager.isChildProfileActive = false
        manager.bindAdultAuthority(owner)
        XCTAssertTrue(manager.admitsAdSdkStart(owner))
        current = false
        XCTAssertFalse(manager.admitsAdSdkStart(owner))
        current = true
        manager.bindAdultAuthority(owner)
        XCTAssertFalse(manager.admitsAdSdkStart(owner))
    }
}

@MainActor
final class BannerPlacementPolicyTests: XCTestCase {
    func testBannerOnlyPlacementInventoryHasExactlyTwelveStableSlotsAndNoLiveIDs() {
        XCTAssertEqual(Set(BannerPlacement.allCases.map(\.rawValue)), Set([
            "dictionary_home_word", "dictionary_home_weekly_goal", "word_detail_card",
            "word_detail_examples", "grammar_library", "grammar_lesson_end",
            "read_library", "learn_progress", "search_results", "duels_lobby",
            "history_list", "saved_list"
        ]))
        XCTAssertFalse(AdConfig.isEnabled)
        for placement in BannerPlacement.allCases {
            XCTAssertFalse(AdResources.productionSlot(for: placement).configured)
            #if DEBUG
            XCTAssertEqual(AdConfig.slot(for: placement).admob, "ca-app-pub-3940256099942544/2435281174")
            XCTAssertEqual(AdConfig.slot(for: placement).yandex, "demo-banner-yandex")
            #else
            XCTAssertFalse(AdConfig.slot(for: placement).configured)
            XCTAssertFalse(AdConfig.canLoadBanners)
            #endif
        }
    }

    func testPhysicalDispatchReceiptCannotAuthorizeOtherGeneration() {
        let first = BannerRenderLeg(provider: .google, attemptId: 0, width: 320, resetGeneration: UUID())
        let second = BannerRenderLeg(provider: .yandex, attemptId: 1, width: 320, resetGeneration: first.resetGeneration)
        let receipt = BannerDispatchReceipt()
        XCTAssertFalse(receipt.matches(first))
        receipt.mark(first)
        XCTAssertTrue(receipt.matches(first))
        XCTAssertFalse(receipt.matches(second))
        receipt.clear()
        XCTAssertFalse(receipt.matches(first))
    }

    @MainActor
    func testInlineScopeRequiresExplicitPlacementAndLiveParentAndChildAdmission() {
        var parent = true
        var child = true
        let root = InlineAdScope(placements: [.duelsLobby], readySnapshot: false, current: { parent })
        let leaf = root.restricting { child }
        XCTAssertFalse(root.readySnapshot)
        XCTAssertFalse(leaf.readySnapshot)
        XCTAssertTrue(leaf.allows(.duelsLobby))
        XCTAssertFalse(leaf.allows(.wordDetailCard))
        child = false
        XCTAssertFalse(leaf.allows(.duelsLobby))
        child = true
        parent = false
        XCTAssertFalse(leaf.allows(.duelsLobby))

        let defaultScope = InlineAdScope(placements: [.searchResults], current: { true })
        XCTAssertTrue(defaultScope.readySnapshot)
    }

    func testMeasuredBannerHeightRejectsInvalidAndOversizeCandidates() {
        XCTAssertNil(BannerMeasuredHeight.firstValid([0, -.infinity, .nan, 251, 260]))
        XCTAssertEqual(BannerMeasuredHeight.firstValid([251, 0, 90, 120]), 90)
        XCTAssertEqual(BannerMeasuredHeight.firstValid([250]), 250)
        XCTAssertFalse(BannerMeasuredHeight.isValid(.infinity))
    }

    func testBannerMountPinsFirstEligibleWidthAndDuplicateGeometryDoesNotRemount() {
        var width = BannerMountWidth()
        XCTAssertEqual(width.observe(0), .unchanged)
        XCTAssertEqual(width.observe(299), .unchanged)
        XCTAssertEqual(width.currentWidth, 0)
        XCTAssertEqual(width.observe(300), .admitted)
        XCTAssertEqual(width.currentWidth, 300)
        XCTAssertEqual(width.observe(300), .unchanged)
        XCTAssertFalse(width.retired)
    }

    func testBannerMountWidthChangeRetiresUntilFreshMountEvenWhenWidthReturns() {
        for changedWidth in [0, 299, 301, 640] {
            var width = BannerMountWidth()
            XCTAssertEqual(width.observe(300), .admitted)
            XCTAssertEqual(width.observe(changedWidth), .retired)
            XCTAssertTrue(width.retired)
            XCTAssertEqual(width.currentWidth, 0)
            XCTAssertEqual(width.observe(300), .unchanged)
            XCTAssertEqual(width.observe(640), .unchanged)
            XCTAssertEqual(width.currentWidth, 0)
            var newMount = BannerMountWidth()
            XCTAssertEqual(newMount.observe(640), .admitted)
        }
    }

    func testBannerMountMeasuredWidthSafelyRejectsInvalidGeometry() {
        XCTAssertEqual(BannerMountWidth.measured(.nan), 0)
        XCTAssertEqual(BannerMountWidth.measured(.infinity), 0)
        XCTAssertEqual(BannerMountWidth.measured(-1), 0)
        XCTAssertEqual(BannerMountWidth.measured(CGFloat(Int.max)), 0)
        XCTAssertEqual(BannerMountWidth.measured(300.9), 300)
    }

    func testBannerViewportProximityDefersBelowFoldAndAdmitsNonScrollViewOrNearFold() {
        XCTAssertTrue(BannerViewportProximity.isNearViewport(minY: 5000, viewportHeight: nil))
        XCTAssertTrue(BannerViewportProximity.isNearViewport(minY: 5000, viewportHeight: 0))
        XCTAssertTrue(BannerViewportProximity.isNearViewport(minY: 5000, viewportHeight: .nan))
        XCTAssertTrue(BannerViewportProximity.isNearViewport(minY: 300, viewportHeight: 800))
        XCTAssertTrue(BannerViewportProximity.isNearViewport(minY: 960, viewportHeight: 800))
        XCTAssertFalse(BannerViewportProximity.isNearViewport(minY: 961, viewportHeight: 800))
        XCTAssertFalse(BannerViewportProximity.isNearViewport(minY: .nan, viewportHeight: 800))
        XCTAssertFalse(BannerViewportProximity.isNearViewport(minY: .infinity, viewportHeight: 800))
    }

    func testInlineNativeLegRejectsOldWidthResetAndProviderCallbacks() {
        let generation = UUID()
        let first = BannerRenderLeg(provider: .yandex, attemptId: 0, width: 320, resetGeneration: generation)
        let changedWidth = BannerRenderLeg(provider: .yandex, attemptId: 0, width: 480, resetGeneration: UUID())
        let returnedWidth = BannerRenderLeg(provider: .yandex, attemptId: 0, width: 320, resetGeneration: UUID())
        let fallback = BannerRenderLeg(provider: .google, attemptId: 1, width: 320, resetGeneration: generation)
        XCTAssertTrue(first.accepts(.yandexLoaded(attemptId: 0), current: first))
        XCTAssertFalse(first.accepts(.yandexLoaded(attemptId: 0), current: changedWidth))
        XCTAssertFalse(first.accepts(.yandexTimedOut(attemptId: 0), current: returnedWidth))
        XCTAssertFalse(first.accepts(.yandexLoaded(attemptId: 0), current: fallback))
        XCTAssertFalse(fallback.accepts(.googleLoaded(attemptId: 0), current: fallback))
        XCTAssertTrue(fallback.accepts(.googleLoaded(attemptId: 1), current: fallback))
    }

    @MainActor
    func testInterstitialCompatibilityCompletionDoesNotWait() {
        var finished = 0
        AdsManager.shared.recordFinishedRound()
        AdsManager.shared.showInterstitialIfDue { finished += 1 }
        XCTAssertEqual(finished, 1)
    }
}

final class YandexConsentLatchTests: XCTestCase {
    func testRevocationDoesNotTouchSDKWithoutGrantAndIsIdempotent() {
        var latch = YandexConsentLatch()
        var writes: [Bool] = []
        latch.revoke { writes.append($0) }
        XCTAssertEqual(writes, [])
        latch.apply(false) { writes.append($0) }
        latch.revoke { writes.append($0) }
        XCTAssertEqual(writes, [false])
        latch.apply(true) { writes.append($0) }
        XCTAssertTrue(latch.granted)
        latch.revoke { writes.append($0) }
        latch.revoke { writes.append($0) }
        XCTAssertFalse(latch.granted)
        XCTAssertEqual(writes, [false, true, false])
    }
}
