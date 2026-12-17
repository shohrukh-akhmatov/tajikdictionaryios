import XCTest
@testable import TajikDictionary

final class DelayedTransferTests: XCTestCase {
    typealias Transfer = DelayedTransfer
    private let scope = Transfer.Scope(profileID: "adult-a", requestID: "request", revision: "v1")
    private let due: Int64 = 604_800_100

    private func make(at: Int64 = 100, alternate: Transfer.Scope? = nil, context: String = "new",
                      prompt: String = "Synthetic unseen prompt", approved: Bool = true) -> Transfer? {
        Transfer.create(
            first: .init(scope: scope, attemptID: "attempt", originalContextID: "old", submittedAtMs: at),
            probe: .init(scope: alternate ?? scope, unseenContextID: context, prompt: prompt,
                         sameSkillAndUnseenReviewed: approved)
        )
    }

    // D7-02/03: domain-only elapsed boundary and transient clock rollback.
    func testBoundaryOverdueAndRollbackBeforeCommit() throws {
        let state = try XCTUnwrap(make())
        XCTAssertNil(state.prompt(currentScope: scope, nowMs: due - 1))
        XCTAssertEqual(state.prompt(currentScope: scope, nowMs: due), "Synthetic unseen prompt")
        XCTAssertEqual(state.prompt(currentScope: scope, nowMs: due + 40_000), "Synthetic unseen prompt")
        XCTAssertNil(state.prompt(currentScope: scope, nowMs: due - 1))
        XCTAssertNil(state.submit(currentScope: scope, nowMs: due - 1, response: "early", wasUnaided: true)
            .committed(currentScope: scope))
    }

    // D7-01: reject invalid vetted-profile evidence; caller owns durable first selection.
    func testInvalidOrUnvettedEvidenceCannotCreateProbe() {
        XCTAssertNil(make(at: 0))
        XCTAssertNil(make(at: .max))
        XCTAssertNil(make(context: "old"))
        XCTAssertNil(make(context: " "))
        XCTAssertNil(make(prompt: " "))
        XCTAssertNil(make(approved: false))
        XCTAssertNil(make(alternate: .init(profileID: "adult-a", requestID: "request", revision: "v2")))
    }

    // D7-05: deny changed scope; return to identical scope does not alter pending evidence.
    func testScopeChangesDoNotRevealOrWrite() throws {
        let state = try XCTUnwrap(make())
        for wrong in [
            Transfer.Scope(profileID: "adult-b", requestID: "request", revision: "v1"),
            Transfer.Scope(profileID: "adult-a", requestID: "other", revision: "v1"),
            Transfer.Scope(profileID: "adult-a", requestID: "request", revision: "v2")
        ] {
            XCTAssertNil(state.prompt(currentScope: wrong, nowMs: due))
            XCTAssertNil(state.submit(currentScope: wrong, nowMs: due, response: "not allowed", wasUnaided: true)
                .committed(currentScope: scope))
            XCTAssertNil(state.submit(currentScope: scope, nowMs: due, response: "accepted", wasUnaided: true)
                .committed(currentScope: wrong))
        }
    }

    // D7-04/06: prompt-only output above; blank rejection and immutable independent commit.
    func testFirstOriginalResponseIsImmutableThroughRetriesAndRollback() throws {
        let state = try XCTUnwrap(make())
        for invalid in ["  \n", "\u{0085}\u{00A0}", String(repeating: "😀", count: 1_001)] {
            XCTAssertNil(state.submit(currentScope: scope, nowMs: due, response: invalid, wasUnaided: true)
                .committed(currentScope: scope))
        }
        XCTAssertNotNil(state.submit(currentScope: scope, nowMs: due, response: "on time", wasUnaided: true).committed(currentScope: scope))
        XCTAssertNil(state.submit(currentScope: scope, nowMs: due, response: "guided", wasUnaided: false)
            .committed(currentScope: scope))
        let committed = state.submit(currentScope: scope, nowMs: due + 1, response: "\u{0085}\u{00A0}original  ", wasUnaided: true)
        XCTAssertNil(committed.prompt(currentScope: scope, nowMs: due - 1))
        XCTAssertNil(committed.prompt(currentScope: scope, nowMs: due + 2))
        let retry = committed.submit(currentScope: scope, nowMs: due + 2, response: "replacement", wasUnaided: true)
        let evidence = try XCTUnwrap(retry.committed(currentScope: scope))
        XCTAssertEqual(evidence.originalResponse, "\u{0085}\u{00A0}original  ")
        XCTAssertEqual(evidence.scope, scope)
        XCTAssertEqual(evidence.firstAttemptID, "attempt")
        XCTAssertEqual(evidence.probeContextID, "new")
        XCTAssertEqual(evidence.submittedAtMs, due + 1)
    }
}
