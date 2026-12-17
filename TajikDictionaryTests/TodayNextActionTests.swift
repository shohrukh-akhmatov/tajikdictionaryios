import XCTest
@testable import TajikDictionary

final class TodayNextActionTests: XCTestCase {
    typealias Selector = TodayNextAction

    func testApprovedSavedTargetPrefersDelayedThenRecallThenAuthentic() {
        var target = Selector.Snapshot(targetID: "saved:12", source: .saved, approved: true,
                                       delayedDueMs: 100, recallDueMs: 99, authenticReady: true)
        XCTAssertEqual(Selector.select(target, nowMs: 100),
                       .init(targetID: "saved:12", action: .delayedRecall,
                             rationaleTg: "Вақти санҷиши дертар расид."))
        target.delayedDueMs = 101
        XCTAssertEqual(Selector.select(target, nowMs: 100).action, .recall)
        target.recallDueMs = 0
        XCTAssertEqual(Selector.select(target, nowMs: 100).action, .authenticTask)
    }

    func testStarterIgnoresDueTimestampsAndRequiresReviewToFallback() {
        var target = Selector.Snapshot(targetID: "starter:1", source: .reviewedStarter, approved: true,
                                       delayedDueMs: 50, recallDueMs: 50)
        XCTAssertEqual(Selector.select(target, nowMs: 50).action, .reviewedStarter)
        target.authenticReady = true
        XCTAssertEqual(Selector.select(target, nowMs: 50).action, .authenticTask)
        let unapproved = Selector.Snapshot(targetID: "starter:1", source: .reviewedStarter, approved: false,
                                           authenticReady: true)
        XCTAssertEqual(Selector.select(unapproved, nowMs: 50).action, .none)
    }

    func testMissingUnapprovedBlankAndInvalidClockReturnNoAction() {
        let blank = Selector.Snapshot(targetID: " \n", source: .saved, approved: true,
                                      delayedDueMs: 5)
        let unapproved = Selector.Snapshot(targetID: "valid", source: .saved, approved: false,
                                           delayedDueMs: 5, authenticReady: true)
        let approved = Selector.Snapshot(targetID: "valid", source: .saved, approved: true,
                                         delayedDueMs: 5, authenticReady: true)
        for (target, now) in [(nil as Selector.Snapshot?, Int64(5)), (blank, 5),
                              (unapproved, 5), (approved, 0), (approved, -1)] {
            XCTAssertEqual(Selector.select(target, nowMs: now),
                           .init(targetID: nil, action: .none,
                                 rationaleTg: "Ҳоло маводи тасдиқшуда барои оғоз нест."))
        }
    }

    func testFutureAbsentOrNegativeDueDatesDoNotLaunchAndSavedCannotFallback() {
        let target = Selector.Snapshot(targetID: "saved:12", source: .saved, approved: true,
                                       delayedDueMs: 101, recallDueMs: -1)
        XCTAssertEqual(Selector.select(target, nowMs: 100),
                       .init(targetID: nil, action: .none,
                             rationaleTg: "Ҳоло барои ин калима машқи омода нест."))
    }
}
