import XCTest
@testable import TajikDictionary

final class TodayActionBindingTests: XCTestCase {
    typealias Binding = TodayActionBinding

    private let active = Binding.ProfileScope(profileID: "learner-a", activationGeneration: 1)

    private func snapshot(scope: Binding.ProfileScope? = nil, content: Binding.ProfileScope? = nil,
                          target: String = "saved:1", routeTarget: String? = nil,
                          routeScope: Binding.ProfileScope? = nil,
                          routeKey: String = "review:1", approved: Bool = true,
                          due: Int64 = 10, routeAction: TodayNextAction.Action = .recall,
                          hasRoute: Bool = true) -> Binding.Snapshot {
        let scope = scope ?? active
        return .init(activeScope: scope, contentScope: content ?? scope,
                     selectionInputs: .init(targetID: target, source: .saved,
                                            approved: approved, recallDueMs: due),
                     resolvedRoute: hasRoute
                        ? .init(scope: routeScope ?? scope, targetID: routeTarget ?? target,
                                action: routeAction, routeKey: routeKey)
                        : nil)
    }

    func testValidOfferRoundTripsOnlyOnMatchingLatestState() throws {
        let latest = snapshot()
        let offer = try XCTUnwrap(Binding.render(latest, nowMs: 10))
        XCTAssertEqual(Binding.authorize(offer, latest: latest, nowMs: 10), offer.route)
        XCTAssertNil(Binding.authorize(offer, latest: nil, nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(target: "saved:2"), nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(routeKey: "other-route"), nowMs: 10))
    }

    func testScopeMustMatchAndSwitchBackStillInvalidatesOldOffer() throws {
        let offer = try XCTUnwrap(Binding.render(snapshot(), nowMs: 10))
        let other = Binding.ProfileScope(profileID: "learner-b", activationGeneration: 2)
        let reactivated = Binding.ProfileScope(profileID: "learner-a", activationGeneration: 3)
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(scope: other), nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(scope: reactivated), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(scope: reactivated, content: active), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(scope: reactivated, routeScope: active), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(scope: .init(profileID: "learner-a", activationGeneration: 0)),
                                     nowMs: 10))
    }

    func testMissingWrongOrBlankRouteCannotLaunch() {
        XCTAssertNil(Binding.render(snapshot(hasRoute: false), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(routeTarget: "saved:2"), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(routeAction: .delayedRecall), nowMs: 10))
        XCTAssertNil(Binding.render(snapshot(routeKey: " \n"), nowMs: 10))
    }

    func testApprovalAndDueStateAreRevalidatedAtTap() throws {
        let offer = try XCTUnwrap(Binding.render(snapshot(), nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(approved: false), nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(due: 11), nowMs: 10))
        XCTAssertNil(Binding.authorize(offer, latest: snapshot(), nowMs: 9))
    }
}
