#if DEBUG
import XCTest
@testable import TajikDictionary

final class TodayPrivateRouteEpochTests: XCTestCase {
    @MainActor
    func testProfileAssignmentInvalidatesExactOldRouteEvenOnReturn() throws {
        let suite = "TodayPrivateRouteEpochTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let original = settings.activeProfileId
        let revision = Data([1, 2, 3])
        func current() -> TodayActionChoices.Identity {
            .init(privateProfile: settings.activeProfileId, activation: settings.privateTodayActivation,
                  candidateRevision: revision)
        }

        let old = current()
        settings.activeProfileId = original
        XCTAssertEqual(old, current())
        settings.activeProfileId = "test-other-profile"
        XCTAssertNotEqual(old, current())
        settings.activeProfileId = original
        XCTAssertNotEqual(old, current())

        var choices = TodayActionChoices()
        choices.observe(old)
        choices.skip(old)
        choices.observe(current())
        XCTAssertFalse(choices.canStart(old))
        XCTAssertTrue(choices.canStart(current()))
    }

    @MainActor
    func testEffectiveProfileEligibilityChangeInvalidatesEvenWhenIDReturns() throws {
        let suite = "TodayPrivateRouteEpochTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let adult = settings.activeProfile
        var edited = adult
        edited.name = "Unrelated edit"
        let initial = settings.privateTodayActivation
        settings.profiles = [edited]
        XCTAssertEqual(settings.privateTodayActivation, initial)

        edited.kind = .child
        settings.profiles = [edited]
        let child = settings.privateTodayActivation
        XCTAssertNotEqual(child, initial)
        settings.profiles = [adult]
        XCTAssertNotEqual(settings.privateTodayActivation, initial)
        XCTAssertNotEqual(settings.privateTodayActivation, child)

        let beforeFallback = settings.privateTodayActivation
        var fallback = adult
        fallback.id = "fallback"
        settings.profiles = [fallback]
        XCTAssertEqual(settings.activeProfile.id, "fallback")
        XCTAssertNotEqual(settings.privateTodayActivation, beforeFallback)
    }

    @MainActor
    func testUnregisteringAndRestoringDefaultProfileNeverRevivesToken() throws {
        let suite = "TodayPrivateRouteEpochTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let adult = LearnerProfile.defaultProfile()
        settings.activeProfileId = adult.id
        settings.profiles = [adult]
        let original = settings.privateTodayActivation
        settings.profiles = []
        XCTAssertEqual(settings.activeProfile.kind, adult.kind)
        XCTAssertEqual(settings.activeProfile.id, adult.id)
        let removed = settings.privateTodayActivation
        XCTAssertNotEqual(removed, original)
        settings.profiles = [adult]
        XCTAssertNotEqual(settings.privateTodayActivation, original)
        XCTAssertNotEqual(settings.privateTodayActivation, removed)
    }

    @MainActor
    func testSameIDBackupMergeRevokesPrivateOfferAndPreservesFirstResponse() throws {
        let suite = "TodayPrivateRouteEpochTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.mode = .tjEn
        let profile = settings.activeProfile
        XCTAssertFalse(profile.isChild)
        let direction = try XCTUnwrap(TodayPrivateLookup.directionEpoch(settings: settings))
        let oldToken = settings.currentActivationToken
        let scope = TodayFirstResponseScope(profileID: profile.id, candidateID: "candidate", revision: "r1")
        let response = TodayFirstAttempt(text: "I would like a book.", submittedAt: Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(
            settings.todayLearningSlots.commitFirstAttempt(
                text: response.text, scope: scope, token: oldToken, now: response.submittedAt
            ),
            .committed(response)
        )

        func routeIdentity() -> TodayActionChoices.Identity {
            .init(privateProfile: settings.activeProfileId, activation: settings.privateTodayActivation,
                  candidateRevision: Data([1]))
        }
        let oldOffer = routeIdentity()
        var choices = TodayActionChoices()
        choices.observe(oldOffer)
        XCTAssertTrue(choices.canStart(oldOffer))

        let imported = settings.upsertImportedProfile(
            profile, settingsBackup: .init(), makeActive: false
        )
        XCTAssertEqual(imported?.id, profile.id)
        XCTAssertEqual(settings.activeProfileId, profile.id)
        XCTAssertEqual(settings.activeProfile.kind, profile.kind)
        XCTAssertEqual(TodayPrivateLookup.directionEpoch(settings: settings), direction)
        let currentOffer = routeIdentity()
        XCTAssertNotEqual(currentOffer, oldOffer)
        choices.observe(currentOffer)
        XCTAssertFalse(choices.canStart(oldOffer))
        XCTAssertTrue(choices.canStart(currentOffer))
        XCTAssertFalse(settings.isTokenLive(oldToken))
        XCTAssertTrue(settings.isTokenLive(settings.currentActivationToken))
        XCTAssertEqual(settings.todayLearningSlots.loadFirstAttempt(for: scope, token: oldToken), .unauthorized)
        XCTAssertEqual(
            settings.todayLearningSlots.loadFirstAttempt(for: scope, token: settings.currentActivationToken),
            .committed(response)
        )
    }

    func testNewCandidateBytesChangePrivateIdentity() {
        let epoch = UUID()
        let one = TodayActionChoices.Identity(privateProfile: "adult", activation: epoch,
                                              candidateRevision: Data([1]))
        let two = TodayActionChoices.Identity(privateProfile: "adult", activation: epoch,
                                              candidateRevision: Data([2]))
        XCTAssertNotEqual(one, two)
    }

    @MainActor
    func testPrivateLookupDirectionAwayAndBackCannotReviveAnOldRoute() throws {
        let suite = "TodayPrivateRouteEpochTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.mode = .tjEn
        let oldDirection = try XCTUnwrap(TodayPrivateLookup.directionEpoch(settings: settings))
        let profileActivation = settings.privateTodayActivation
        let token = settings.currentActivationToken

        settings.mode = .tjEn
        XCTAssertEqual(TodayPrivateLookup.directionEpoch(settings: settings), oldDirection)
        settings.studyMode = .tjRu
        XCTAssertEqual(TodayPrivateLookup.directionEpoch(settings: settings), oldDirection)

        settings.mode = .tjRu
        XCTAssertNil(TodayPrivateLookup.directionEpoch(settings: settings))
        settings.mode = .tjEn
        let newDirection = try XCTUnwrap(TodayPrivateLookup.directionEpoch(settings: settings))
        XCTAssertNotEqual(newDirection, oldDirection)
        // D7 memory and profile-only capabilities must not be reset by a dictionary-mode switch.
        XCTAssertEqual(settings.privateTodayActivation, profileActivation)
        XCTAssertTrue(settings.isTokenLive(token))
    }

}
#endif
