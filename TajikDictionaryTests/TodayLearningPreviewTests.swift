#if DEBUG
import XCTest
@testable import TajikDictionary

final class TodayLearningPreviewTests: XCTestCase {
    @MainActor
    func testPreviewRestartAndDelayedActions() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var profile = "a"
        let store = TodayLearningSlotStore(defaults: defaults) { profile }
        let lesson = PreviewLesson(store: store, profileID: profile)
        let now = Date(timeIntervalSince1970: 100)
        var s = try XCTUnwrap(lesson.apply(.resume, from: nil, now: now))
        for id in ["place", "item", "reason"] {
            s = try XCTUnwrap(lesson.apply(.answer(questionID: id, choice: 0), from: s, now: now))
        }
        s = try XCTUnwrap(lesson.apply(.submitAnswers, from: s, now: now))
        XCTAssertEqual(s.mode, .text)
        let stale = s
        s = try XCTUnwrap(lesson.apply(.edit("draft"), from: s, now: now))
        XCTAssertNil(lesson.apply(.edit("late"), from: stale, now: now))
        XCTAssertFalse(s.showsModel)
        profile = "b"
        XCTAssertNil(lesson.apply(.submit, from: s, now: now))
        profile = "a"
        XCTAssertEqual(lesson.apply(.resume, from: nil, now: now), s)
        s = try XCTUnwrap(lesson.apply(.submit, from: s, now: now))
        XCTAssertTrue(s.showsModel)
        let due = try XCTUnwrap(s.dueAt)
        let reopened = PreviewLesson(store: store, profileID: profile)
        XCTAssertEqual(reopened.apply(.resume, from: nil, now: due)?.step, .writing)
        s = try XCTUnwrap(reopened.apply(.selfCheck(.retry), from: s, now: due))
        XCTAssertEqual(s.step, .probe)
        XCTAssertFalse(s.showsStory)
        XCTAssertFalse(s.showsModel)
        s = try XCTUnwrap(reopened.apply(.editProbe("new answer"), from: s, now: due))
        s = try XCTUnwrap(reopened.apply(.submitProbe, from: s, now: due))
        XCTAssertEqual(reopened.apply(.resume, from: nil, now: due), s)
        XCTAssertEqual(s.first?.response, "draft")
        XCTAssertEqual(s.probe?.response, "new answer")
    }
}
#endif
