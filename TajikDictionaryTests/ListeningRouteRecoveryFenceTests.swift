import Foundation
import XCTest
@testable import TajikDictionary

final class ListeningRouteRecoveryFenceTests: XCTestCase {
    @MainActor
    private func identity(_ id: String = "A", activation: UUID, session: UUID,
                          role: ProfileKind = .adult, mode: DictionaryMode = .tjEn,
                          objects: [NSObject]) -> ListeningVisitIdentity {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: id,
            createdAtMs: 42, kind: role, activation: activation,
            contextID: ObjectIdentifier(objects[1]), containerID: ObjectIdentifier(objects[2]))
        return .init(origin: .init(owner: owner, practiceSessionID: session, mode: mode),
                     repositoryID: ObjectIdentifier(objects[3]))
    }

    @MainActor
    func testSameOwnerExplicitRetryCreatesOnlyOneFreshVisit() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(activation: UUID(), session: UUID(), objects: objects)
        let route = ListeningRouteRecoveryFence(), oldVisit = ListeningVisitFence()
        XCTAssertTrue(route.mount(owner))
        XCTAssertFalse(route.mount(owner))
        XCTAssertNil(route.ticket)
        let oldStep = try XCTUnwrap(oldVisit.begin(observed: owner, foreground: true))
        route.markUnavailable(owner)
        let ticket = try XCTUnwrap(route.ticket)
        route.markUnavailable(owner) // duplicate inactive callbacks
        XCTAssertEqual(route.ticket, ticket)
        XCTAssertFalse(route.consume(ticket, observed: owner, foreground: false))
        XCTAssertTrue(oldVisit.retire())
        XCTAssertTrue(route.consume(ticket, observed: owner, foreground: true))
        XCTAssertFalse(route.consume(ticket, observed: owner, foreground: true))
        XCTAssertNil(oldVisit.begin(observed: owner, foreground: true))
        let fresh = ListeningVisitFence()
        let freshStep = try XCTUnwrap(fresh.begin(observed: owner, foreground: true))
        XCTAssertNotEqual(freshStep.visitID, oldStep.visitID)
        XCTAssertFalse(fresh.allows(oldStep, observed: owner, foreground: true))
        XCTAssertTrue(fresh.allows(freshStep, observed: owner, foreground: true))
        route.markUnavailable(owner)
        let laterTicket = try XCTUnwrap(route.ticket)
        XCTAssertNotEqual(laterTicket, ticket)
        XCTAssertFalse(route.consume(ticket, observed: owner, foreground: true))
        XCTAssertTrue(route.consume(laterTicket, observed: owner, foreground: true))
    }

    @MainActor
    func testAnyTrueOwnerLossPermanentlyPreventsRetryEvenAfterABA() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID()
        let original = identity(activation: activation, session: session, objects: objects)
        var otherStore = objects
        otherStore[2] = NSObject()
        var otherRepository = objects
        otherRepository[3] = NSObject()
        let replacements: [ListeningVisitIdentity?] = [
            nil,
            identity("B", activation: activation, session: session, objects: objects),
            identity(activation: UUID(), session: session, objects: objects),
            identity(activation: activation, session: UUID(), objects: objects),
            identity(activation: activation, session: session, role: .child, objects: objects),
            identity(activation: activation, session: session, mode: .tjRu, objects: objects),
            identity(activation: activation, session: session, objects: otherStore),
            identity(activation: activation, session: session, objects: otherRepository),
        ]
        for replacement in replacements {
            let route = ListeningRouteRecoveryFence()
            XCTAssertTrue(route.mount(original))
            route.markUnavailable(original)
            let ticket = try XCTUnwrap(route.ticket)
            XCTAssertFalse(route.observe(replacement))
            XCTAssertFalse(route.admits(original))
            route.markUnavailable(original)
            XCTAssertNil(route.ticket)
            XCTAssertFalse(route.consume(ticket, observed: original, foreground: true))
            XCTAssertFalse(route.mount(original))
        }
    }

    @MainActor
    func testInitialUnprovenOwnerAndDismissedRouteCannotRemint() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(activation: UUID(), session: UUID(), objects: objects)
        let unproven = ListeningRouteRecoveryFence()
        XCTAssertFalse(unproven.mount(nil))
        XCTAssertFalse(unproven.mount(owner))
        unproven.markUnavailable(owner)
        XCTAssertNil(unproven.ticket)
        let dismissed = ListeningRouteRecoveryFence()
        XCTAssertTrue(dismissed.mount(owner))
        dismissed.markUnavailable(owner)
        let ticket = try XCTUnwrap(dismissed.ticket)
        dismissed.close()
        XCTAssertFalse(dismissed.consume(ticket, observed: owner, foreground: true))
        dismissed.markUnavailable(owner)
        XCTAssertNil(dismissed.ticket)
    }

    @MainActor
    func testEntitlementChangeDuringDeckLoadRetainsExactLoadStep() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(activation: UUID(), session: UUID(), objects: objects)
        let route = ListeningRouteRecoveryFence(), visit = ListeningVisitFence()
        XCTAssertTrue(route.mount(owner))
        let capturedLoad = try XCTUnwrap(visit.begin(observed: owner, foreground: true))
        XCTAssertFalse(visit.advanceForEntitlementChange(isLoading: true))
        XCTAssertFalse(visit.advanceForEntitlementChange(isLoading: true))
        XCTAssertTrue(visit.allows(capturedLoad, observed: owner, foreground: true))
        // The exact completed deck load still performs its normal rotation.
        visit.advance()
        let renderedQuiz = try XCTUnwrap(visit.step)
        XCTAssertFalse(visit.allows(capturedLoad, observed: owner, foreground: true))
        XCTAssertTrue(visit.advanceForEntitlementChange(isLoading: false))
        XCTAssertFalse(visit.allows(renderedQuiz, observed: owner, foreground: true))
        XCTAssertTrue(visit.retire())
        XCTAssertFalse(visit.advanceForEntitlementChange(isLoading: false))
    }
}
