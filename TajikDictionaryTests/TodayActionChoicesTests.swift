import XCTest
@testable import TajikDictionary

final class TodayActionChoicesTests: XCTestCase {
    private func id(profile: String = "a", generation: Int64 = 1, target: String = "word",
                    action: TodayNextAction.Action = .recall, route: String = "route") -> TodayActionChoices.Identity {
        .init(.init(scope: .init(profileID: profile, activationGeneration: generation),
                    targetID: target, action: action, routeKey: route))
    }

    func testLaterCanBeRestoredAndNilDoesNotShowAnOffer() {
        var state = TodayActionChoices()
        let first = id()
        XCTAssertNil(state.visibility(for: nil))
        XCTAssertEqual(state.visibility(for: first), .start)
        state.observe(first)
        state.deferOffer(first)
        state.observe(nil)
        XCTAssertNil(state.visibility(for: nil))
        XCTAssertEqual(state.visibility(for: first), .later)
        state.showAgain(first)
        XCTAssertEqual(state.visibility(for: first), .start)
    }

    func testSkipCannotBeRestoredButARealReplacementResetsSessionChoice() {
        let first = id()
        for next in [id(profile: "b"), id(generation: 2), id(target: "other"),
                     id(action: .delayedRecall), id(route: "other")] {
            var state = TodayActionChoices()
            state.observe(first)
            state.skip(first)
            state.showAgain(first)
            state.observe(nil)
            XCTAssertEqual(state.visibility(for: first), .skipped)
            XCTAssertNil(state.visibility(for: nil))
            XCTAssertEqual(state.visibility(for: next), .start)
            state.observe(next)
            XCTAssertEqual(state.visibility(for: first), .start)
        }
    }

    func testNewViewSessionDoesNotInheritChoice() {
        var session = TodayActionChoices()
        let first = id()
        session.observe(first)
        session.skip(first)
        XCTAssertEqual(session.visibility(for: first), .skipped)
        XCTAssertEqual(TodayActionChoices().visibility(for: first), .start)
    }
    func testStaleOrUnobservedActionsCannotResetCurrentChoiceOrStart() {
        var state = TodayActionChoices()
        let old = id(route: "old")
        let current = id(route: "current")
        XCTAssertFalse(state.canStart(old))
        state.observe(current)
        XCTAssertTrue(state.canStart(current))
        state.deferOffer(current)
        state.skip(old)
        state.deferOffer(old)
        XCTAssertEqual(state.visibility(for: current), .later)
        XCTAssertFalse(state.canStart(old))
        XCTAssertFalse(state.canStart(current))
    }
}
