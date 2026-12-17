#if DEBUG
import Foundation
import XCTest
@testable import TajikDictionary

final class TodayPrivateScopedResponseTests: XCTestCase {
    private func identity(_ profile: String = "adult", revision: UInt8 = 1, epoch: UUID) -> TodayActionChoices.Identity {
        .init(privateProfile: profile, activation: epoch, candidateRevision: Data([revision]))
    }

    func testFirstAnswerSurvivesReopeningSameScopeWithoutAutoreview() {
        var state = TodayPrivateScopedResponse()
        let route = identity(epoch: UUID())
        XCTAssertFalse(state.submit("before open", route: route))
        state.open(route)
        XCTAssertNil(state.current(route)?.first)
        XCTAssertFalse(state.submit("  ", route: route))
        XCTAssertTrue(state.submit("  original  ", route: route))
        state.open(route)
        XCTAssertFalse(state.submit("duplicate", route: route))
        XCTAssertEqual(state.current(route)?.first, "  original  ")
        XCTAssertNil(state.current(route)?.revealedReview)
    }

    func testScopeChangeAndClearDoNotInheritResponses() {
        var state = TodayPrivateScopedResponse()
        let epoch = UUID()
        let route = identity(epoch: epoch)
        state.open(route)
        XCTAssertTrue(state.submit("committed", route: route))

        for stale in [identity("other", epoch: epoch), identity(revision: 2, epoch: epoch), identity(epoch: UUID())] {
            XCTAssertNil(state.current(stale))
            XCTAssertFalse(state.submit("denied", route: stale))
        }

        let reactivated = identity(epoch: UUID())
        state.open(reactivated)
        XCTAssertNil(state.current(reactivated)?.first)
        XCTAssertFalse(state.submit("stale callback", route: route))
        XCTAssertTrue(state.submit("new scope", route: reactivated))
        state.clear()
        XCTAssertNil(state.current(reactivated))
        XCTAssertFalse(state.submit("after exit", route: reactivated))
        XCTAssertNil(TodayPrivateScopedResponse().current(route))
    }
}
#endif
