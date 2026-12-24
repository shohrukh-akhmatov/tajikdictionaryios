import XCTest
@testable import TajikDictionary

final class RankedQueueLeaseBookTests: XCTestCase {
    private func key(_ id: UUID = UUID(), timer: String = "per_turn_30s", championship: Bool = false) -> RankedQueueKey {
        .init(generation: id, language: "en", timerPolicy: timer, matchFormat: "classic",
              topicFilter: "", championship: championship)
    }

    @MainActor
    func testExactGenerationAndMonotonicCap() {
        let book = RankedQueueLeaseBook<String>(), start = ContinuousClock.now
        let first = key()
        XCTAssertTrue(book.begin(first, owner: "A", now: start))
        XCTAssertFalse(book.begin(key(), owner: "A", now: start))
        XCTAssertFalse(book.waiting(first, echoed: key(first.generation, timer: "per_turn_60s"), now: start))
        XCTAssertTrue(book.waiting(first, echoed: first, now: start))
        XCTAssertTrue(book.canObserve(first, now: start.advanced(by: .milliseconds(59999))))
        XCTAssertFalse(book.canObserve(first, now: start.advanced(by: .seconds(60))))
        XCTAssertFalse(book.canObserve(first, now: start.advanced(by: .milliseconds(-1))))
        XCTAssertFalse(book.matched(first, echoed: first, now: start.advanced(by: .seconds(60))))
        XCTAssertTrue(book.beginCancel(first))
        XCTAssertFalse(book.beginCancel(first))
        XCTAssertFalse(book.matched(first, echoed: first, now: start))
        XCTAssertFalse(book.cleared(first, echoed: key()))
        XCTAssertTrue(book.cleared(first, echoed: first))
        XCTAssertTrue(book.begin(key(), owner: "A", now: start.advanced(by: .seconds(61))))
    }

    @MainActor
    func testUncertainExitRetainsExactLeaseUntilExplicitSameOwnerRecovery() {
        let book = RankedQueueLeaseBook<String>(), start = ContinuousClock.now
        let first = key(championship: true)
        XCTAssertTrue(book.begin(first, owner: "A", now: start))
        book.unknown(first)
        XCTAssertFalse(book.canObserve(first, now: start))
        XCTAssertFalse(book.beginCancel(first))
        XCTAssertFalse(book.begin(key(), owner: "B", now: start.advanced(by: .seconds(120))))
        XCTAssertNil(book.beginRecovery(owner: "B"))
        XCTAssertEqual(book.beginRecovery(owner: "A"), first)
        XCTAssertNil(book.beginRecovery(owner: "A"))
        XCTAssertFalse(book.cleared(first, echoed: key(first.generation, championship: false)))
        book.unknown(first)
        XCTAssertEqual(book.beginRecovery(owner: "A"), first)
        XCTAssertTrue(book.cleared(first, echoed: first))
        XCTAssertTrue(book.begin(key(), owner: "B", now: start))
        XCTAssertFalse(book.cleared(first, echoed: first))
    }

    @MainActor
    func testExactMatchWinsOnlyBeforeCancel() {
        let book = RankedQueueLeaseBook<String>(), start = ContinuousClock.now
        let first = key()
        XCTAssertTrue(book.begin(first, owner: "A", now: start))
        XCTAssertFalse(book.matched(first, echoed: key(first.generation, timer: "per_turn_60s"), now: start))
        XCTAssertTrue(book.matched(first, echoed: first, now: start))
        XCTAssertFalse(book.beginCancel(first))
        XCTAssertTrue(book.begin(key(), owner: "A", now: start))
        XCTAssertFalse(book.matched(first, echoed: first, now: start))
    }

    @MainActor
    func testBoundedReplyRaceRetiresBeforeResumeAndIgnoresLateClear() async {
        let book = RankedQueueLeaseBook<String>(), start = ContinuousClock.now
        let first = key()
        XCTAssertTrue(book.begin(first, owner: "A", now: start))
        XCTAssertTrue(book.waiting(first, echoed: first, now: start))
        // Stop action reserves cancellation synchronously.
        XCTAssertTrue(book.beginCancel(first))
        XCTAssertFalse(book.matched(first, echoed: first, now: start))
        var retirementCount = 0
        let race = RankedQueueReplyRace(onUnconfirmed: {
            retirementCount += 1
            book.unknown(first)
        })
        let reply: RankedQueueReply? = await withCheckedContinuation { continuation in
            race.setContinuation(continuation)
            race.resolve(nil)
            // Simulated late old response cannot change the first outcome.
            race.resolve(.cleared(first))
        }
        XCTAssertNil(reply)
        XCTAssertEqual(retirementCount, 1)
        XCTAssertEqual(book.current(first)?.phase, .unknown)
        XCTAssertFalse(book.cleared(first, echoed: first))
        XCTAssertFalse(book.begin(key(), owner: "A", now: start))
        XCTAssertEqual(book.beginRecovery(owner: "A"), first)
        XCTAssertTrue(book.cleared(first, echoed: first))
    }
    func testOriginalRenderedLaunchCannotRemintAtDestination() {
        typealias Ticket = RankedQueueLaunchTicket<String>
        let visit = UUID(), config = UUID()
        XCTAssertTrue(Ticket.canIssue(owner: "A", observedOwner: "A", visit: visit, observedVisit: visit))
        XCTAssertFalse(Ticket.canIssue(owner: "A", observedOwner: "B", visit: visit, observedVisit: visit))
        XCTAssertFalse(Ticket.canIssue(owner: "A", observedOwner: "A", visit: visit, observedVisit: UUID()))
        XCTAssertFalse(Ticket.canIssue(owner: nil, observedOwner: "A", visit: visit, observedVisit: visit))
        XCTAssertFalse(Ticket.canIssue(owner: "A", observedOwner: "A", visit: nil, observedVisit: nil))
        let ticket = Ticket(owner: "A", issuerVisit: visit, configID: config, championship: false)
        XCTAssertTrue(ticket.admits(configID: config, currentOwner: "A"))
        XCTAssertFalse(ticket.admits(configID: config, currentOwner: "B"))
        XCTAssertFalse(ticket.admits(configID: UUID(), currentOwner: "A"))
        XCTAssertFalse(ticket.admits(configID: config, currentOwner: nil))
    }

    func testParentCancellationFencesQueuedDispatchBeforeRaceRetirement() {
        let fence = RankedQueueParentCancellation()
        XCTAssertTrue(fence.admits())
        fence.cancel()
        XCTAssertFalse(fence.admits())
        fence.cancel()
        XCTAssertFalse(fence.admits())
        XCTAssertTrue(RankedQueueParentCancellation().admits())
    }
}
