import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class PrivateCallIngressTests: XCTestCase {
    private let settings = NSObject()
    private let context = NSObject()
    private let container = NSObject()
    private let activation = UUID()
    private let session = UUID()

    private func owner(id: String = "adult", kind: ProfileKind = .adult,
                       activationID: UUID? = nil, sessionID: UUID? = nil) -> PrivateCallIngressOwner {
        let origin = WordGameLaunchOrigin(owner: .init(settingsID: ObjectIdentifier(settings),
            profileID: id, createdAtMs: 1, kind: kind, activation: activationID ?? activation,
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
            practiceSessionID: sessionID ?? session, mode: .tjEn)
        return .init(origin: origin, profileIDBytes: Data(id.utf8))
    }

    private func capability() throws -> PrivateCallCapability {
        // Synthetic syntax only; all-zero bytes are not an issued live capability.
        let url = try XCTUnwrap(URL(string: "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-" +
            String(repeating: "A", count: 43)))
        guard case .privateCall(let typed)? = StrictAppLinks.parse(url) else {
            throw NSError(domain: "PrivateCallIngressFixture", code: 1)
        }
        return typed
    }

    func testMountedInvitationRetirementCannotRevokeReplacementHandoff() throws {
        let token = try capability()
        let adult = owner()
        let repository = NSObject(), service = NSObject()
        let scope = PrivateCallMountedScope(owner: adult.origin, activeProfileID: adult.profileIDBytes,
            repository: repository, lexiconVersion: "fixture-v1", service: service)
        let id = UUID(), visit = UUID(), epoch = UUID()
        let first = PrivateCallIngressHandoff(id: id, rootVisit: visit, owner: adult,
            invitation: PrivateInvitation(token))
        // Even a copied identifier is not the same invitation object.
        let second = PrivateCallIngressHandoff(id: id, rootVisit: visit, owner: adult,
            invitation: PrivateInvitation(token))
        let mounted = PrivateCallMountedReceipt(scope: scope, hubEpoch: epoch, visit: UUID(), incomingHandoff: first)
        let replacement = PrivateCallIngressContext(handoff: second, parentCurrent: { true })
        XCTAssertTrue(mounted.admitsIncoming(.init(handoff: first, parentCurrent: { true })))
        XCTAssertFalse(mounted.admitsIncoming(.init(handoff: first, parentCurrent: { false })))
        XCTAssertFalse(mounted.admitsIncoming(replacement))
        XCTAssertFalse(mounted.admitsIncoming(nil))
        mounted.retireInvitation()
        XCTAssertFalse(first.invitation.valid)
        XCTAssertTrue(second.invitation.valid)
        // A retired original cannot be readmitted even with a stale affirmative parent.
        XCTAssertFalse(mounted.admitsIncoming(.init(handoff: first, parentCurrent: { true })))
        let creator = PrivateCallMountedReceipt(scope: scope, hubEpoch: epoch, visit: UUID(), incomingHandoff: nil)
        XCTAssertTrue(creator.admitsIncoming(nil))
        XCTAssertFalse(creator.admitsIncoming(replacement))
        creator.retireInvitation()
        XCTAssertTrue(second.invitation.valid)
    }

    func testIncomingRequiresAnIdleOrClosedCreator() throws {
        let request = try XCTUnwrap(PrivateCallCreateRequest(requestId: "fixture-request", lexiconVersion: "fixture-v1"))
        let known = PrivateCallKnownCall(request: request, callId: "fixture-call", expiresAtMs: 1)
        let cancel = try XCTUnwrap(PrivateCallCancelRequest(callId: "fixture-call", requestId: "fixture-cancel"))
        let token = String(repeating: "A", count: 43)
        let raw = Data("{\"status\":\"waiting\",\"callId\":\"fixture-call\",\"token\":\"\(token)\",\"expiresAtMs\":1}".utf8)
        guard case .waiting(let waiting)? = PrivateCallWire.decodeCreate(raw, lookup: false) else {
            return XCTFail("Synthetic waiting receipt")
        }
        let reservation = PrivateCallReservation(matchId: "fixture-match", generation: 1, readyDeadlineMs: 1)
        XCTAssertTrue(PrivateCallStage.permitsIncoming(creatorStage: .idle, creatorBusy: false))
        XCTAssertTrue(PrivateCallStage.permitsIncoming(creatorStage: .closed, creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .idle, creatorBusy: true))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .closed, creatorBusy: true))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .unavailable, creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .createUnknown(request), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .recoverKnown(known), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .recoverToken(known), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .recoverCancel(known, cancel), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .waiting(waiting), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .statusUnknown(waiting), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .cancelUnknown(waiting, cancel), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .reserved(callId: "fixture-call", reservation: reservation), creatorBusy: false))
        XCTAssertFalse(PrivateCallStage.permitsIncoming(creatorStage: .reservedUnknown(callId: "fixture-call", reservation: reservation), creatorBusy: false))
    }

    func testExplicitRawRegistryRequiredInsteadOfFallbackAdult() {
        let adult = owner()
        let profile = LearnerProfile(id: "adult", name: "Fixture", avatar: "x",
            colorHex: "#000000", kind: .adult, createdAtMs: 1)
        let raw = Data("[{\"id\":\"adult\",\"kind\":\"adult\",\"createdAt\":1}]".utf8)
        func observation(_ bytes: Data?, activeID: String?) -> QualifiedStoreRegistrationObservation {
            .init(settingsID: adult.origin.owner.settingsID, rawProfiles: bytes, rawActiveID: activeID,
                  observedProfiles: [profile], observedActiveID: "adult", activation: activation,
                  applicationSupportRoot: nil, cached: [])
        }
        XCTAssertTrue(PrivateCallIngressOwner.registryMatches(observation(raw, activeID: "adult"), origin: adult.origin))
        XCTAssertFalse(PrivateCallIngressOwner.registryMatches(observation(nil, activeID: "adult"), origin: adult.origin))
        XCTAssertFalse(PrivateCallIngressOwner.registryMatches(observation(raw, activeID: nil), origin: adult.origin))
        XCTAssertFalse(PrivateCallIngressOwner.registryMatches(observation(raw, activeID: "other"), origin: adult.origin))
    }

    func testColdUnknownChildAndUnmountedNeverBind() throws {
        let token = try capability()
        let unmounted = PrivateCallIngressState()
        XCTAssertFalse(unmounted.receive(token, renderedVisit: nil,
            renderedEpoch: unmounted.routeEpoch, observedOwner: owner()))
        XCTAssertNil(unmounted.pending)
        for first: PrivateCallIngressOwner? in [nil, owner(kind: .child)] {
            let state = PrivateCallIngressState()
            state.appear(first)
            XCTAssertNil(state.rootVisit)
            state.appear(owner()) // Delayed appearance cannot mint a replacement.
            XCTAssertFalse(state.receive(token, renderedVisit: state.rootVisit,
                renderedEpoch: state.routeEpoch, observedOwner: owner()))
            XCTAssertNil(state.pending)
        }
    }

    func testWarmOfferOnlyExactFreshExplicitTransferAndStaleCloseDenial() throws {
        let token = try capability()
        let adult = owner()
        let state = PrivateCallIngressState()
        state.appear(adult)
        let visit = try XCTUnwrap(state.rootVisit)
        let epoch = state.routeEpoch
        XCTAssertTrue(state.receive(token, renderedVisit: visit, renderedEpoch: epoch, observedOwner: adult))
        let first = try XCTUnwrap(state.pending)
        XCTAssertNil(state.handoff)
        XCTAssertFalse(state.transfer(first, observedOwner: owner(id: "other")))
        XCTAssertTrue(state.transfer(first, observedOwner: adult))
        XCTAssertNil(state.pending)
        XCTAssertTrue(state.isCurrent(first, observedOwner: adult))
        XCTAssertFalse(state.transfer(first, observedOwner: adult))
        XCTAssertTrue(state.receive(token, renderedVisit: visit, renderedEpoch: state.routeEpoch, observedOwner: adult))
        let next = try XCTUnwrap(state.pending)
        XCTAssertNotEqual(first.id, next.id)
        XCTAssertFalse(state.isCurrent(first, observedOwner: adult))
        state.close(first)
        XCTAssertEqual(state.pending, next)
        XCTAssertTrue(state.transfer(next, observedOwner: adult))
        state.close(first)
        XCTAssertTrue(state.isCurrent(next, observedOwner: adult))
    }

    func testRouteRevocationAndOwnerABARejectDelayedLinkAndTap() throws {
        let token = try capability()
        let adult = owner()
        let state = PrivateCallIngressState()
        state.appear(adult)
        let visit = try XCTUnwrap(state.rootVisit)
        let epoch = state.routeEpoch
        XCTAssertTrue(state.receive(token, renderedVisit: visit, renderedEpoch: epoch, observedOwner: adult))
        let offer = try XCTUnwrap(state.pending)
        // A competing/malformed VIEW, route departure or inactive scene.
        XCTAssertFalse(state.receive(nil, renderedVisit: visit, renderedEpoch: state.routeEpoch, observedOwner: adult))
        XCTAssertFalse(state.transfer(offer, observedOwner: adult))
        XCTAssertFalse(state.receive(token, renderedVisit: visit, renderedEpoch: epoch, observedOwner: adult))
        XCTAssertTrue(state.receive(token, renderedVisit: visit, renderedEpoch: state.routeEpoch, observedOwner: adult))
        let current = try XCTUnwrap(state.pending)
        state.revokeRoute()
        XCTAssertFalse(state.transfer(current, observedOwner: adult))
        state.ownerChanged(owner(activationID: UUID(), sessionID: UUID()))
        state.ownerChanged(adult)
        state.appear(adult)
        XCTAssertNil(state.rootVisit)
        XCTAssertFalse(state.receive(token, renderedVisit: visit, renderedEpoch: state.routeEpoch, observedOwner: adult))
    }

    func testRawProfileBytesAndRealAppearanceTokenAreDistinct() throws {
        let token = try capability()
        let state = PrivateCallIngressState()
        let composed = owner(id: "caf\u{00E9}")
        let decomposed = owner(id: "cafe\u{0301}")
        XCTAssertNotEqual(composed, decomposed)
        state.appear(composed)
        let oldVisit = try XCTUnwrap(state.rootVisit)
        XCTAssertFalse(state.receive(token, renderedVisit: oldVisit, renderedEpoch: state.routeEpoch,
                                     observedOwner: decomposed))
        XCTAssertTrue(state.receive(token, renderedVisit: oldVisit, renderedEpoch: state.routeEpoch,
                                    observedOwner: composed))
        let first = try XCTUnwrap(state.pending)
        state.disappear()
        XCTAssertNil(state.pending)
        state.appear(composed)
        XCTAssertNotEqual(state.rootVisit, oldVisit)
        XCTAssertFalse(state.transfer(first, observedOwner: composed))
        XCTAssertFalse(state.receive(token, renderedVisit: oldVisit, renderedEpoch: state.routeEpoch,
                                     observedOwner: composed))
    }

    func testColdOfferUnboundCaptureIsRedactedAndSingleSlot() throws {
        let rawToken = String(repeating: "A", count: 43)
        let url = try XCTUnwrap(URL(string: "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-" + rawToken))
        guard case .privateCall(let token)? = StrictAppLinks.parse(url) else {
            return XCTFail("token parse")
        }
        let state = PrivateCallIngressState()
        XCTAssertTrue(state.captureColdOffer(token))
        let first = try XCTUnwrap(state.coldOffer)
        XCTAssertFalse(String(describing: first).contains(rawToken))
        XCTAssertFalse(String(reflecting: first).contains(rawToken))
        XCTAssertNil(state.pending)
        XCTAssertNil(state.handoff)
        // Second cold arrival replaces and revokes the first slot.
        XCTAssertTrue(state.captureColdOffer(token))
        let second = try XCTUnwrap(state.coldOffer)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(first.revoked)
        XCTAssertFalse(first.isValid())
        XCTAssertTrue(second.isValid())
    }

    func testColdOfferBindsOnceOnlyWhenAllProofsHold() throws {
        let token = try capability()
        let adult = owner()
        let now = ContinuousClock.now
        let state = PrivateCallIngressState()
        XCTAssertTrue(state.captureColdOffer(token, now: now))

        // Missing any single proof must leave cold offer unbound.
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: false, hasCompletedOnboarding: true,
                                           competingModal: false, sceneActive: true, observedOwner: adult, now: now))
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: false,
                                           competingModal: false, sceneActive: true, observedOwner: adult, now: now))
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                           competingModal: true, sceneActive: true, observedOwner: adult, now: now))
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                           competingModal: false, sceneActive: false, observedOwner: adult, now: now))
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                           competingModal: false, sceneActive: true, observedOwner: nil, now: now))
        XCTAssertNotNil(state.coldOffer)
        XCTAssertNil(state.pending)
        XCTAssertNil(state.handoff)

        // All proofs simultaneously true binds ONCE into neutral pending offer (not handoff).
        XCTAssertTrue(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                          competingModal: false, sceneActive: true, observedOwner: adult, now: now))
        XCTAssertNil(state.coldOffer)
        let bound = try XCTUnwrap(state.pending)
        XCTAssertNil(state.handoff)

        // Second bind attempt always fails.
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                           competingModal: false, sceneActive: true, observedOwner: adult, now: now))

        // Explicit neutral Open tap transfers to handoff; acceptance still requires separate Hub tap.
        XCTAssertTrue(state.transfer(bound, observedOwner: adult))
        XCTAssertNil(state.pending)
        XCTAssertTrue(state.isCurrent(bound, observedOwner: adult))
        XCTAssertNil(bound.invitation.reply)
    }

    func testColdOfferRevokedByCompetingURLOwnerRoleChangeSceneDepartureAndExpiry() throws {
        let token = try capability()
        let adult = owner()
        let now = ContinuousClock.now

        // Competing/malformed URL revokes cold offer.
        let competingState = PrivateCallIngressState()
        XCTAssertTrue(competingState.captureColdOffer(token, now: now))
        XCTAssertFalse(competingState.captureColdOffer(nil, now: now))
        XCTAssertNil(competingState.coldOffer)

        // Child role immediately revokes and permanently retires.
        let childState = PrivateCallIngressState()
        XCTAssertTrue(childState.captureColdOffer(token, now: now))
        XCTAssertFalse(childState.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                                competingModal: false, sceneActive: true,
                                                observedOwner: owner(kind: .child), now: now))
        XCTAssertNil(childState.coldOffer)
        XCTAssertFalse(childState.captureColdOffer(token, now: now))

        // Owner switch A -> B -> A revokes and permanently retires.
        let ownerState = PrivateCallIngressState()
        ownerState.appear(adult)
        XCTAssertTrue(ownerState.captureColdOffer(token, now: now))
        ownerState.ownerChanged(owner(id: "other"))
        ownerState.ownerChanged(adult)
        XCTAssertNil(ownerState.coldOffer)
        XCTAssertFalse(ownerState.captureColdOffer(token, now: now))

        // Scene departure revokes cold offer immediately.
        let sceneState = PrivateCallIngressState()
        XCTAssertTrue(sceneState.captureColdOffer(token, now: now))
        sceneState.revokeRoute()
        XCTAssertNil(sceneState.coldOffer)

        // Monotonic 60s expiry revokes cold offer.
        let expiryState = PrivateCallIngressState()
        XCTAssertTrue(expiryState.captureColdOffer(token, now: now))
        let expired = now.advanced(by: .seconds(60))
        XCTAssertFalse(expiryState.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                                 competingModal: false, sceneActive: true,
                                                 observedOwner: adult, now: expired))
        XCTAssertNil(expiryState.coldOffer)
        XCTAssertNil(expiryState.pending)
    }

    func testColdOfferCannotBeExtendedPastOriginalDeadlineAfterBind() throws {
        let token = try capability()
        let adult = owner()
        let start = ContinuousClock.now
        let state = PrivateCallIngressState()
        XCTAssertTrue(state.captureColdOffer(token, now: start))
        let justBeforeExpiry = start.advanced(by: .seconds(59))
        XCTAssertTrue(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                          competingModal: false, sceneActive: true,
                                          observedOwner: adult, now: justBeforeExpiry))
        XCTAssertNotNil(state.pending)
        XCTAssertNil(state.coldOffer)
        // Even after expiry check via bind with nil, no second offer exists.
        XCTAssertFalse(state.bindColdOffer(defaultTabApplied: true, hasCompletedOnboarding: true,
                                           competingModal: false, sceneActive: true,
                                           observedOwner: adult, now: start.advanced(by: .seconds(61))))
    }
}
