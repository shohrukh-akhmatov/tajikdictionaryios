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
}
