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
