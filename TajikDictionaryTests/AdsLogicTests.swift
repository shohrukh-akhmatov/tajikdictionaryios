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
    private func reduce(_ state: BannerWaterfallState, _ event: BannerWaterfallEvent) -> BannerWaterfallState {
        BannerWaterfall.reduce(state, event, hasGoogleUnit: true)
    }

    func testYandexFailureWithoutGoogleUnitExhausts() {
        let next = BannerWaterfall.reduce(BannerWaterfallState(), .yandexFailed(attemptId: 0), hasGoogleUnit: false)
        XCTAssertEqual(next, BannerWaterfallState(provider: .exhausted, attemptId: 1))
    }

    func testStartsAtYandexOrSkipsToGoogle() {
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: true), BannerWaterfallState(provider: .yandex, attemptId: 0))
        XCTAssertEqual(BannerWaterfallState.initial(tryYandex: false), BannerWaterfallState(provider: .google, attemptId: 1))
    }

    func testYandexLoadMarksLoaded() {
        let next = reduce(BannerWaterfallState(), .yandexLoaded(attemptId: 0))
        XCTAssertEqual(next, BannerWaterfallState(provider: .yandex, attemptId: 0, loaded: true))
    }

    func testYandexFailureMovesToGoogle() {
        XCTAssertEqual(reduce(BannerWaterfallState(), .yandexFailed(attemptId: 0)), BannerWaterfallState(provider: .google, attemptId: 1))
    }

    func testYandexTimeoutMovesToGoogle() {
        XCTAssertEqual(reduce(BannerWaterfallState(), .yandexTimedOut(attemptId: 0)), BannerWaterfallState(provider: .google, attemptId: 1))
    }

    func testLateYandexCallbackIsIgnoredAfterMovingOn() {
        let google = BannerWaterfallState(provider: .google, attemptId: 1)
        XCTAssertEqual(reduce(google, .yandexLoaded(attemptId: 0)), google)
        XCTAssertEqual(reduce(google, .yandexFailed(attemptId: 0)), google)
    }

    func testGoogleLoadMarksLoaded() {
        let google = BannerWaterfallState(provider: .google, attemptId: 1)
        XCTAssertEqual(reduce(google, .googleLoaded(attemptId: 1)), BannerWaterfallState(provider: .google, attemptId: 1, loaded: true))
    }

    func testGoogleFailureExhausts() {
        let google = BannerWaterfallState(provider: .google, attemptId: 1)
        XCTAssertEqual(reduce(google, .googleFailed(attemptId: 1)), BannerWaterfallState(provider: .exhausted, attemptId: 2))
        XCTAssertEqual(reduce(google, .googleTimedOut(attemptId: 1)), BannerWaterfallState(provider: .exhausted, attemptId: 2))
    }

    func testTimeoutAfterLoadIsIgnored() {
        let loaded = BannerWaterfallState(provider: .yandex, attemptId: 0, loaded: true)
        XCTAssertEqual(reduce(loaded, .yandexTimedOut(attemptId: 0)), loaded)
        let googleLoaded = BannerWaterfallState(provider: .google, attemptId: 1, loaded: true)
        XCTAssertEqual(reduce(googleLoaded, .googleTimedOut(attemptId: 1)), googleLoaded)
    }

    func testEventForOtherProviderWithSameAttemptIsIgnored() {
        let yandex = BannerWaterfallState()
        XCTAssertEqual(reduce(yandex, .googleLoaded(attemptId: 0)), yandex)
        XCTAssertEqual(reduce(yandex, .googleFailed(attemptId: 0)), yandex)
    }

    func testExhaustedIsTerminal() {
        let exhausted = BannerWaterfallState(provider: .exhausted, attemptId: 2)
        XCTAssertEqual(reduce(exhausted, .googleLoaded(attemptId: 2)), exhausted)
        XCTAssertEqual(reduce(exhausted, .yandexLoaded(attemptId: 2)), exhausted)
    }
}

final class TcfConsentSignalsTests: XCTestCase {
    private let allPurposes = String(repeating: "1", count: 11)

    func testOutsideGdprAllowsEverything() {
        let signals = TcfConsentSignals(gdprApplies: 0, purposeConsents: nil, additionalConsent: nil)
        XCTAssertTrue(signals.allowsStorage(consentNotRequired: false))
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: false))
        XCTAssertTrue(signals.allowsPersonalization(consentNotRequired: false))
    }

    func testUnknownGdprFollowsUmpStatus() {
        let signals = TcfConsentSignals(gdprApplies: nil, purposeConsents: nil, additionalConsent: nil)
        XCTAssertFalse(signals.allowsYandex(consentNotRequired: false))
        XCTAssertTrue(signals.allowsYandex(consentNotRequired: true))
        XCTAssertFalse(signals.allowsPersonalization(consentNotRequired: false))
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
            XCTAssertFalse(AdConfig.slot(for: placement).configured)
        }
    }

    @MainActor
    func testInlineScopeRequiresExplicitPlacementAndLiveParentAndChildAdmission() {
        var parent = true
        var child = true
        let root = InlineAdScope(placements: [.duelsLobby], current: { parent })
        let leaf = root.restricting { child }
        XCTAssertTrue(leaf.allows(.duelsLobby))
        XCTAssertFalse(leaf.allows(.wordDetailCard))
        child = false
        XCTAssertFalse(leaf.allows(.duelsLobby))
        child = true
        parent = false
        XCTAssertFalse(leaf.allows(.duelsLobby))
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
