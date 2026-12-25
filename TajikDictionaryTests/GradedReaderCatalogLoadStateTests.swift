import Foundation
import XCTest
@testable import TajikDictionary

final class GradedReaderCatalogLoadStateTests: XCTestCase {
    private func scope(visit: UUID = UUID(), publicReadOnly: Bool = false,
                       repository: NSObject? = nil) -> GradedReaderCatalogScope {
        .init(visit: visit, registeredLaunch: nil, publicLaunch: nil,
            mountedRegistered: nil, mountedPublic: nil, owner: nil,
            ownerProfileBytes: nil, repositoryID: repository.map { ObjectIdentifier($0) },
            publicReadOnly: publicReadOnly)
    }

    func testSinglePhysicalAttemptAndImmutableReadyReuse() throws {
        let current = scope()
        var state = GradedReaderCatalogLoadState()
        let attempt = try XCTUnwrap(state.begin(scope: current))
        XCTAssertEqual(state.phase, .loading)
        XCTAssertNil(state.begin(scope: current))
        XCTAssertNil(state.begin(scope: scope()))
        XCTAssertEqual(state.finish(id: UUID(), currentScope: current, loaded: true), .ignored)
        XCTAssertEqual(state.activeAttempt, attempt)
        XCTAssertEqual(state.finish(id: attempt.id, currentScope: current, loaded: true), .confirmed)
        XCTAssertEqual(state.phase, .ready)
        XCTAssertNil(state.activeAttempt)
        XCTAssertNil(state.begin(scope: current))
        XCTAssertNil(state.begin(scope: scope()))
        XCTAssertEqual(state.finish(id: attempt.id, currentScope: current, loaded: false), .ignored)
        XCTAssertEqual(state.phase, .ready)
    }

    func testRetiredScopeNeverPublishesOrReleasesSuccessorSlot() throws {
        let old = scope(), next = scope(publicReadOnly: true)
        var state = GradedReaderCatalogLoadState()
        let first = try XCTUnwrap(state.begin(scope: old))
        XCTAssertNil(state.begin(scope: next)) // physical call has not returned
        XCTAssertEqual(state.finish(id: first.id, currentScope: next, loaded: true), .retired)
        XCTAssertEqual(state.phase, .idle)
        let replacement = try XCTUnwrap(state.begin(scope: next))
        XCTAssertNotEqual(first.id, replacement.id)
        XCTAssertEqual(state.finish(id: first.id, currentScope: next, loaded: true), .ignored)
        XCTAssertEqual(state.activeAttempt, replacement)
        XCTAssertEqual(state.finish(id: replacement.id, currentScope: nil, loaded: true), .retired)
        XCTAssertEqual(state.phase, .idle)
        XCTAssertNil(state.activeAttempt)
        XCTAssertNil(state.begin(scope: nil))
    }

    func testFailureNeedsExactExplicitRetryAndRenderedScope() throws {
        let visit = UUID(), repo = NSObject(), other = NSObject()
        let current = scope(visit: visit, repository: repo)
        let replacement = scope(visit: visit, repository: other)
        var state = GradedReaderCatalogLoadState()
        let first = try XCTUnwrap(state.begin(scope: current))
        XCTAssertEqual(state.finish(id: first.id, currentScope: current, loaded: false), .unavailable)
        guard case .unavailable(let ticket) = state.phase else { return XCTFail("No retry receipt") }
        XCTAssertNil(state.begin(scope: current))
        XCTAssertNil(state.begin(scope: current, retry: UUID(), renderedRetryScope: current))
        XCTAssertNil(state.begin(scope: current, retry: ticket))
        XCTAssertNil(state.begin(scope: replacement, retry: ticket, renderedRetryScope: current))
        let retry = try XCTUnwrap(state.begin(scope: replacement, retry: ticket, renderedRetryScope: replacement))
        XCTAssertNil(state.begin(scope: replacement, retry: ticket, renderedRetryScope: replacement))
        XCTAssertEqual(state.finish(id: retry.id, currentScope: replacement, loaded: false), .unavailable)
        guard case .unavailable(let laterTicket) = state.phase else { return XCTFail("No successor retry receipt") }
        XCTAssertNotEqual(ticket, laterTicket)
        XCTAssertNil(state.begin(scope: replacement, retry: ticket, renderedRetryScope: replacement))
        let later = try XCTUnwrap(state.begin(scope: replacement, retry: laterTicket, renderedRetryScope: replacement))
        XCTAssertEqual(state.finish(id: later.id, currentScope: replacement, loaded: true), .confirmed)
        XCTAssertNil(state.begin(scope: replacement))
    }

    func testBackgroundABARequiresFreshVisitAndRejectsOldPhysicalCompletion() throws {
        let repo = NSObject()
        let firstVisit = try XCTUnwrap(GradedReaderCatalogLoadState.reconciledVisit(nil,
            visible: true, foreground: true, eligible: true))
        let firstScope = scope(visit: firstVisit, publicReadOnly: true, repository: repo)
        var state = GradedReaderCatalogLoadState()
        let physical = try XCTUnwrap(state.begin(scope: firstScope))

        let retiredVisit = GradedReaderCatalogLoadState.reconciledVisit(firstVisit,
            visible: true, foreground: false, eligible: true)
        XCTAssertNil(retiredVisit)
        XCTAssertEqual(state.activeAttempt, physical)
        XCTAssertNil(state.begin(scope: nil))

        let resumedVisit = try XCTUnwrap(GradedReaderCatalogLoadState.reconciledVisit(retiredVisit,
            visible: true, foreground: true, eligible: true))
        XCTAssertNotEqual(resumedVisit, firstVisit)
        XCTAssertEqual(GradedReaderCatalogLoadState.reconciledVisit(resumedVisit,
            visible: true, foreground: true, eligible: true), resumedVisit)
        let resumedScope = scope(visit: resumedVisit, publicReadOnly: true, repository: repo)
        XCTAssertNil(state.begin(scope: resumedScope)) // physical slot not returned yet
        XCTAssertEqual(state.finish(id: physical.id, currentScope: resumedScope, loaded: true), .retired)
        let next = try XCTUnwrap(state.begin(scope: resumedScope))
        XCTAssertEqual(state.finish(id: physical.id, currentScope: resumedScope, loaded: true), .ignored)
        XCTAssertEqual(state.activeAttempt, next)
        XCTAssertEqual(state.finish(id: next.id, currentScope: resumedScope, loaded: true), .confirmed)

        // Once immutable content was confirmed in this route, another
        // foreground visit reuses it without another physical read.
        let laterVisit = try XCTUnwrap(GradedReaderCatalogLoadState.reconciledVisit(nil,
            visible: true, foreground: true, eligible: true))
        XCTAssertNil(state.begin(scope: scope(visit: laterVisit, publicReadOnly: true, repository: repo)))
        XCTAssertNil(GradedReaderCatalogLoadState.reconciledVisit(laterVisit,
            visible: false, foreground: true, eligible: true))
        XCTAssertNil(GradedReaderCatalogLoadState.reconciledVisit(laterVisit,
            visible: true, foreground: true, eligible: false))
    }
}
