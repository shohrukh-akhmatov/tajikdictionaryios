import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class OnboardingDraftPersistenceTests: XCTestCase {
    private var pristine: PreOpenStorageInventory {
        .init(classification: .pristine, scannedAt: Date(timeIntervalSince1970: 1),
              appSupportPath: nil, documentsPath: nil, backupPaths: [],
              legacyStores: [], sidecars: [], orphanSidecars: [],
              opaqueLegacyBackupFiles: [], qualifiedBackupFiles: [], freshRegistrationMarkers: [],
              ambiguousEntries: [], unreadablePaths: [])
    }

    private func withSettings(_ body: (SettingsStore, UserDefaults) throws -> Void) throws {
        let suite = "OnboardingDraft-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousLanguage = AppLanguage.current
        defer {
            defaults.removePersistentDomain(forName: suite)
            AppLanguage.current = previousLanguage
        }
        try body(SettingsStore(defaults: defaults, preOpenInventory: pristine), defaults)
    }

    // Synthetic receipt for the synchronous setter/readback seam, no real
    // store, mounted UI, or native lifecycle claim in these tests.
    private func receipt(_ settings: SettingsStore) -> OnboardingLaunchReceipt {
        let profile = settings.activeProfile
        let objectID = ObjectIdentifier(settings)
        let owner = WordGameMountedOwner(settingsID: objectID, profileID: profile.id,
            createdAtMs: profile.createdAtMs, kind: profile.kind, activation: settings.savedWordActivation,
            contextID: objectID, containerID: objectID)
        return .init(id: UUID(), owner: owner, mode: settings.mode, studyMode: settings.studyMode,
                     appLanguage: settings.appLanguage, anchor: settings.routineAnchor,
                     modeActivation: settings.dictionaryModeActivation, studySession: settings.practiceSessionID)
    }

    func testPendingMarkerSurvivesSettingsAndLegacyFallbackStillWorks() throws {
        try withSettings { settings, defaults in
            XCTAssertEqual(settings.onboardingPersistenceMarker, .absent)
            settings.hasCompletedOnboarding = false
            XCTAssertEqual(settings.onboardingPersistenceMarker, .pending)
            settings.mode = .uzEn
            let restart = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertEqual(restart.onboardingPersistenceMarker, .pending)
            XCTAssertFalse(restart.hasCompletedOnboarding)
            defaults.removeObject(forKey: "has_completed_onboarding")
            let legacy = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertEqual(legacy.onboardingPersistenceMarker, .absent)
            XCTAssertTrue(legacy.hasCompletedOnboarding)
            XCTAssertTrue(legacy.onboardingReleaseReady)
        }
    }

    func testLegacyFallbackCannotReviveAfterAnExplicitCompletionWrite() throws {
        try withSettings { _, defaults in
            defaults.set(DictionaryMode.uzEn.rawValue, forKey: "dictionary_mode")
            let legacy = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertTrue(legacy.hasCompletedOnboarding)
            XCTAssertTrue(legacy.onboardingReleaseReady)
            XCTAssertTrue(legacy.allowsLegacyOnboardingDiscovery)
            XCTAssertFalse(legacy.onboardingRecoveryRequired)
            legacy.hasCompletedOnboarding = true
            XCTAssertTrue(legacy.onboardingReleaseReady)
            defaults.removeObject(forKey: "has_completed_onboarding")
            XCTAssertEqual(legacy.onboardingPersistenceMarker, .absent)
            XCTAssertTrue(legacy.hasCompletedOnboarding)
            XCTAssertFalse(legacy.onboardingReleaseReady)
            XCTAssertFalse(legacy.allowsLegacyOnboardingDiscovery)
            XCTAssertTrue(legacy.onboardingRecoveryRequired)
            XCTAssertNil(defaults.object(forKey: "has_completed_onboarding"))
        }
    }

    func testLegacyFallbackRequiresOriginalUsageEvidenceStillPresent() throws {
        try withSettings { _, defaults in
            defaults.set(DictionaryMode.uzEn.rawValue, forKey: "dictionary_mode")
            let legacy = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertTrue(legacy.onboardingReleaseReady)
            defaults.removeObject(forKey: "dictionary_mode")
            defaults.set("system", forKey: "appearance_theme")
            XCTAssertFalse(legacy.onboardingReleaseReady)
            XCTAssertTrue(legacy.onboardingRecoveryRequired)
            XCTAssertNil(defaults.object(forKey: "has_completed_onboarding"))
        }
    }

    func testExplicitPendingOrCompletedMarkerRemovalDoesNotBecomeLegacy() throws {
        try withSettings { settings, defaults in
            settings.hasCompletedOnboarding = false
            settings.mode = .uzEn
            defaults.removeObject(forKey: "has_completed_onboarding")
            XCTAssertFalse(settings.onboardingReleaseReady)
            XCTAssertFalse(settings.allowsLegacyOnboardingDiscovery)
            XCTAssertTrue(settings.onboardingRecoveryRequired)
            XCTAssertNil(defaults.object(forKey: "has_completed_onboarding"))
            defaults.set(true, forKey: "has_completed_onboarding")
            let complete = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertTrue(complete.onboardingReleaseReady)
            defaults.removeObject(forKey: "has_completed_onboarding")
            XCTAssertTrue(complete.hasCompletedOnboarding)
            XCTAssertFalse(complete.onboardingReleaseReady)
            XCTAssertFalse(complete.allowsLegacyOnboardingDiscovery)
            XCTAssertTrue(complete.onboardingRecoveryRequired)
            XCTAssertNil(defaults.object(forKey: "has_completed_onboarding"))
        }
    }

    func testMalformedPresentMarkerNeverFallsThroughOrGetsOverwritten() throws {
        try withSettings { _, defaults in
            defaults.set("tjEn", forKey: "dictionary_mode")
            defaults.set("invalid", forKey: "has_completed_onboarding")
            let malformed = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertEqual(malformed.onboardingPersistenceMarker, .unconfirmed)
            XCTAssertFalse(malformed.hasCompletedOnboarding)
            XCTAssertFalse(malformed.onboardingReleaseReady)
            XCTAssertFalse(malformed.allowsLegacyOnboardingDiscovery)
            XCTAssertTrue(malformed.onboardingRecoveryRequired)
            XCTAssertEqual(defaults.string(forKey: "has_completed_onboarding"), "invalid")
            defaults.set(1, forKey: "has_completed_onboarding")
            let numeric = SettingsStore(defaults: defaults, preOpenInventory: pristine)
            XCTAssertEqual(numeric.onboardingPersistenceMarker, .unconfirmed)
            XCTAssertFalse(numeric.hasCompletedOnboarding)
            XCTAssertFalse(numeric.onboardingReleaseReady)
            XCTAssertFalse(numeric.allowsLegacyOnboardingDiscovery)
            XCTAssertTrue(numeric.onboardingRecoveryRequired)
            XCTAssertEqual(defaults.integer(forKey: "has_completed_onboarding"), 1)
        }
    }

    func testSkipAppliesOnlyRoutineAndPreservesLanguagePreferences() throws {
        try withSettings { settings, _ in
            settings.hasCompletedOnboarding = false
            settings.mode = .uzEn
            settings.studyMode = .ruEn
            settings.appLanguage = .uzbek
            let original = receipt(settings)
            let draft = OnboardingSetupDraft(anchor: .morningTea)
            XCTAssertTrue(OnboardingFinish.apply(draft, skip: true, receipt: original, settings: settings,
                                                 authorize: { true }))
            XCTAssertEqual(settings.mode, .uzEn)
            XCTAssertEqual(settings.studyMode, .ruEn)
            XCTAssertEqual(settings.appLanguage, .uzbek)
            XCTAssertEqual(settings.routineAnchor, .morningTea)
            XCTAssertTrue(settings.onboardingSetupPersisted(profileID: original.owner.profileID,
                mode: .uzEn, studyMode: .ruEn, language: .uzbek, anchor: .morningTea))
            XCTAssertEqual(settings.onboardingPersistenceMarker, .completed)
        }
    }

    func testSkipWithoutChoicesPreservesDefaults() throws {
        try withSettings { settings, _ in
            settings.hasCompletedOnboarding = false
            let original = receipt(settings)
            XCTAssertTrue(OnboardingFinish.apply(OnboardingSetupDraft(), skip: true,
                receipt: original, settings: settings, authorize: { true }))
            XCTAssertEqual(settings.mode, original.mode)
            XCTAssertEqual(settings.studyMode, original.studyMode)
            XCTAssertEqual(settings.appLanguage, original.appLanguage)
            XCTAssertEqual(settings.routineAnchor, original.anchor)
            XCTAssertEqual(settings.onboardingPersistenceMarker, .completed)
        }
    }

    func testExplicitFinishReadsBackRoutineBeforeCompletionAndRejectsReplay() throws {
        try withSettings { settings, _ in
            settings.hasCompletedOnboarding = false
            settings.mode = .uzEn
            settings.studyMode = .ruEn
            settings.appLanguage = .english
            let original = receipt(settings)
            let draft = OnboardingSetupDraft(anchor: .morningTea)
            var markers: [SettingsStore.OnboardingPersistenceMarker] = []
            XCTAssertTrue(OnboardingFinish.apply(draft, skip: false, receipt: original, settings: settings,
                authorize: {
                    markers.append(settings.onboardingPersistenceMarker)
                    return true
                }))
            XCTAssertEqual(markers.last, .completed)
            XCTAssertTrue(markers.dropLast().allSatisfy { $0 == .pending })
            XCTAssertTrue(settings.onboardingSetupPersisted(profileID: original.owner.profileID,
                mode: .uzEn, studyMode: .ruEn, language: .english, anchor: .morningTea))
            XCTAssertEqual(settings.appLanguage, .english)
            XCTAssertFalse(settings.onboardingSetupPersisted(profileID: "wrong-profile", mode: .uzEn))
            XCTAssertFalse(OnboardingFinish.apply(draft, skip: false, receipt: original, settings: settings,
                                                  authorize: { true }))
        }
    }

    func testFreshDictionaryDefaultsToEnglishTajikAndFinalSwipeIsDeliberate() throws {
        try withSettings { settings, defaults in
            XCTAssertNil(defaults.object(forKey: "dictionary_mode"))
            XCTAssertEqual(settings.mode, .tjEn)
            XCTAssertEqual(settings.studyMode, .tjEn)
            XCTAssertTrue(OnboardingSwipe.finishesLastSlide(horizontal: -100, vertical: 8))
            for (x, y) in [(70.0, 0.0), (-30.0, 0.0), (-100.0, 90.0), (100.0, 0.0)] {
                XCTAssertFalse(OnboardingSwipe.finishesLastSlide(horizontal: x, vertical: y))
            }
        }
    }

    func testRevokedMidSetupDoesNotPersistCompletionOrLaterChoices() throws {
        try withSettings { settings, _ in
            settings.hasCompletedOnboarding = false
            let original = receipt(settings)
            let draft = OnboardingSetupDraft(anchor: .morningTea)
            XCTAssertFalse(OnboardingFinish.apply(draft, skip: false, receipt: original, settings: settings,
                authorize: { settings.routineAnchor == original.anchor }))
            XCTAssertEqual(settings.onboardingPersistenceMarker, .pending)
            XCTAssertFalse(settings.hasCompletedOnboarding)
            XCTAssertEqual(settings.studyMode, original.studyMode)
            XCTAssertEqual(settings.appLanguage, original.appLanguage)
            XCTAssertEqual(settings.routineAnchor, .morningTea)
            XCTAssertEqual(settings.mode, original.mode)
            XCTAssertFalse(OnboardingFinish.apply(draft, skip: false, receipt: original, settings: settings,
                                                  authorize: { true }))
        }
    }
}
