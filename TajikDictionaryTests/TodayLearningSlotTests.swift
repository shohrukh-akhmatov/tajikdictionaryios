import Foundation
import XCTest
@testable import TajikDictionary

final class TodayLearningSlotTests: XCTestCase {
    private let key = TodayLearningSlot.Key(profileID: "guest", fixtureID: "sample")
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func restored(_ slot: TodayLearningSlot) throws -> TodayLearningSlot {
        let data = try JSONEncoder().encode(slot)
        let copy = try JSONDecoder().decode(TodayLearningSlot.self, from: data)
        XCTAssertEqual(copy, slot)
        return copy
    }

    private func writing() throws -> TodayLearningSlot {
        var slot = TodayLearningSlot(key: key)
        XCTAssertEqual(slot.mode, .text)
        slot.reduce(.setMode(.localPlayback), for: key, now: start)
        slot.reduce(.answer(questionID: "a", choice: 1), for: key, now: start)
        slot = try restored(slot)
        slot.reduce(.setMode(.text), for: key, now: start)
        slot.reduce(.submitAnswers, for: key, now: start)
        XCTAssertFalse(slot.showsExplanations)
        XCTAssertEqual(slot.answers["a"], 1)
        for id in ["b", "c"] {
            slot.reduce(.answer(questionID: id, choice: 0), for: key, now: start)
        }
        slot.reduce(.submitAnswers, for: key, now: start)
        XCTAssertTrue(slot.showsExplanations)
        return slot
    }

    func testOnlyExplicitNonblankBoundedSubmissionUnlocksModel() throws {
        var slot = try writing()
        slot.reduce(.edit(" \n"), for: key, now: start)
        slot.reduce(.submit, for: key, now: start)
        slot.reduce(.edit(String(repeating: "😀", count: 1_001)), for: key, now: start)
        slot.reduce(.submit, for: key, now: start)
        XCTAssertNil(slot.first)
        XCTAssertFalse(slot.showsModel)

        slot.reduce(.edit(" original "), for: key, now: start)
        slot = try restored(slot)
        slot.reduce(.selfCheck(.guided), for: key, now: start)
        XCTAssertNil(slot.review)
        XCTAssertNil(slot.dueAt)
        XCTAssertFalse(slot.showsModel)

        slot.reduce(.submit, for: key, now: start)
        XCTAssertTrue(slot.showsModel)
        slot.reduce(.edit("revision"), for: key, now: start)
        slot.reduce(.selfCheck(.retry), for: key, now: start.addingTimeInterval(60))
        slot.reduce(.submit, for: key, now: start.addingTimeInterval(120))
        slot = try restored(slot)
        slot.reduce(.selfCheck(.proceed), for: key, now: start.addingTimeInterval(180))
        XCTAssertEqual(slot.review, .retry)
        XCTAssertEqual(slot.draft, "revision")
        XCTAssertEqual(slot.first?.response, " original ")
        XCTAssertEqual(slot.dueAt, start.addingTimeInterval(604_800))
    }

    func testOverdueProbeWaitsForFirstSelfCheck() throws {
        var slot = try writing()
        slot.reduce(.edit("initial"), for: key, now: start)
        slot.reduce(.submit, for: key, now: start)
        let late = start.addingTimeInterval(604_801)
        slot = try restored(slot)
        slot.reduce(.resume, for: key, now: late)
        XCTAssertEqual(slot.step, .writing)
        XCTAssertTrue(slot.showsModel)
        slot.reduce(.selfCheck(.proceed), for: key, now: late)
        XCTAssertEqual(slot.review, .proceed)
        XCTAssertEqual(slot.dueAt, start.addingTimeInterval(604_800))
        slot = try restored(slot)
        slot.reduce(.resume, for: key, now: late)
        XCTAssertEqual(slot.step, .probe)
        XCTAssertEqual(slot.first?.response, "initial")
    }

    func testProbeBoundaryAndReplayAfterRestart() throws {
        var slot = try writing()
        slot.reduce(.edit("one"), for: key, now: start)
        slot.reduce(.submit, for: key, now: start)
        slot.reduce(.selfCheck(.guided), for: key, now: start)
        let due = start.addingTimeInterval(604_800)
        slot.reduce(.editProbe("early"), for: key, now: due.addingTimeInterval(-0.001))
        XCTAssertTrue(slot.showsModel)
        slot.reduce(.resume, for: key, now: due)
        XCTAssertEqual(slot.step, .probe)
        XCTAssertFalse(slot.showsStory)
        XCTAssertFalse(slot.showsModel)
        XCTAssertFalse(slot.showsExplanations)
        slot.reduce(.submitProbe, for: key, now: due)
        XCTAssertFalse(slot.showsProbeReview)
        slot.reduce(.editProbe("two"), for: key, now: due)
        slot.reduce(.submitProbe, for: key, now: due)
        XCTAssertTrue(slot.showsProbeReview)
        XCTAssertEqual(slot.probe?.response, "two")
        XCTAssertEqual(slot.first?.response, "one")
        slot.reduce(.logProbeHelp, for: key, now: due)
        XCTAssertTrue(slot.probeHelpLogged)
        var copy = try restored(slot)
        for action in [TodayLearningSlot.Action.resume, .submit, .editProbe("three"), .submitProbe] {
            copy.reduce(action, for: key, now: due.addingTimeInterval(60))
        }
        XCTAssertEqual(copy, slot)
    }

    func testBothKeyComponentsMustMatch() throws {
        var slot = try writing()
        let original = slot
        for other in [TodayLearningSlot.Key(profileID: "other", fixtureID: key.fixtureID),
                      .init(profileID: key.profileID, fixtureID: "other")] {
            slot.reduce(.edit("foreign"), for: other, now: start)
            XCTAssertEqual(slot, original)
        }
    }
}
