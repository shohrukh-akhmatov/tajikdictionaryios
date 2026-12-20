import XCTest
@testable import TajikDictionary

final class GrammarLessonLoadTests: XCTestCase {
    func testMissingResultLeavesLoadingForUnavailable() throws {
        var state = GrammarLessonLoad<String>()
        let mount = state.activate()
        let request = try XCTUnwrap(state.begin(topicID: "missing", mount: mount))
        guard case .loading = state.outcome(for: "missing") else { return XCTFail("Expected Loading") }
        XCTAssertTrue(state.finish(request, value: nil, isCancelled: false))
        guard case .unavailable = state.outcome(for: "missing") else { return XCTFail("Expected unavailable") }
        XCTAssertFalse(state.finish(request, value: "Late result", isCancelled: false))
    }

    func testOnlyFreshUncancelledRequestCanPublishAfterTopicChanges() throws {
        var state = GrammarLessonLoad<String>()
        let mount = state.activate()
        let firstA = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        let requestB = try XCTUnwrap(state.begin(topicID: "B", mount: mount))
        let finalA = try XCTUnwrap(state.begin(topicID: "A", mount: mount))

        XCTAssertFalse(state.finish(firstA, value: "Old A", isCancelled: false))
        XCTAssertFalse(state.finish(requestB, value: nil, isCancelled: false))
        XCTAssertFalse(state.finish(finalA, value: "Cancelled A", isCancelled: true))
        guard case .loading = state.outcome(for: "A") else { return XCTFail("Unexpected publication") }

        XCTAssertTrue(state.finish(finalA, value: "Current A", isCancelled: false))
        guard case .loaded(let detail) = state.outcome(for: "A") else { return XCTFail("Expected lesson") }
        XCTAssertEqual(detail, "Current A")
        guard case .loading = state.outcome(for: "B") else { return XCTFail("Exposed another topic") }
    }

    func testCurrentFailedRetryConsumesReceiptBeforeNewAttempt() throws {
        var state = GrammarLessonLoad<String>()
        let mount = state.activate()
        let failed = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        XCTAssertNil(state.failedRequest(for: "A", mount: mount))
        XCTAssertFalse(state.prepareRetry(for: failed, topicID: "A", mount: mount))
        XCTAssertTrue(state.finish(failed, value: nil, isCancelled: false))
        XCTAssertEqual(state.failedRequest(for: "A", mount: mount), failed)
        XCTAssertNil(state.failedRequest(for: "B", mount: mount))
        XCTAssertFalse(state.prepareRetry(for: failed, topicID: "B", mount: mount))
        XCTAssertTrue(state.prepareRetry(for: failed, topicID: "A", mount: mount))
        XCTAssertFalse(state.prepareRetry(for: failed, topicID: "A", mount: mount))
        XCTAssertNil(state.failedRequest(for: "A", mount: mount))
        guard case .loading = state.outcome(for: "A") else { return XCTFail("Expected retry loading") }

        XCTAssertFalse(state.finish(failed, value: "Late old A", isCancelled: false))
        let retry = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        XCTAssertNotEqual(retry, failed)
        XCTAssertFalse(state.finish(failed, value: nil, isCancelled: false))
        XCTAssertTrue(state.finish(retry, value: "Fresh lesson", isCancelled: false))
        XCTAssertNil(state.failedRequest(for: "A", mount: mount))
        XCTAssertFalse(state.prepareRetry(for: retry, topicID: "A", mount: mount))
        guard case .loaded(let lesson) = state.outcome(for: "A") else { return XCTFail("Expected lesson") }
        XCTAssertEqual(lesson, "Fresh lesson")
    }

    func testRepeatedFailureHasItsOwnReceiptEvenAfterTopicRoundTrip() throws {
        var state = GrammarLessonLoad<String>()
        let mount = state.activate()
        let firstA = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        XCTAssertTrue(state.finish(firstA, value: nil, isCancelled: false))
        let b = try XCTUnwrap(state.begin(topicID: "B", mount: mount))
        XCTAssertTrue(state.finish(b, value: nil, isCancelled: false))
        let currentA = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        XCTAssertFalse(state.finish(currentA, value: nil, isCancelled: true))
        XCTAssertNil(state.failedRequest(for: "A", mount: mount))
        XCTAssertTrue(state.finish(currentA, value: nil, isCancelled: false))

        XCTAssertFalse(state.prepareRetry(for: firstA, topicID: "A", mount: mount))
        XCTAssertFalse(state.prepareRetry(for: b, topicID: "A", mount: mount))
        XCTAssertEqual(state.failedRequest(for: "A", mount: mount), currentA)
        XCTAssertTrue(state.prepareRetry(for: currentA, topicID: "A", mount: mount))
        let retry = try XCTUnwrap(state.begin(topicID: "A", mount: mount))
        XCTAssertFalse(state.finish(retry, value: "Cancelled lesson", isCancelled: true))
        XCTAssertTrue(state.finish(retry, value: nil, isCancelled: false))
        XCTAssertFalse(state.prepareRetry(for: currentA, topicID: "A", mount: mount))
        XCTAssertEqual(state.failedRequest(for: "A", mount: mount), retry)
        guard case .unavailable = state.outcome(for: "A") else { return XCTFail("Expected unavailable") }
    }

    func testEarlyTaskWaitsForAppearanceAndAcceptsOneInitialLoad() throws {
        var state = GrammarLessonLoad<String>()
        let earlyMount = state.mount
        XCTAssertNil(earlyMount)
        XCTAssertNil(state.begin(topicID: "A", mount: earlyMount))

        let mounted = state.activate()
        XCTAssertEqual(state.mount, mounted)
        XCTAssertFalse(state.revoke(earlyMount))
        XCTAssertNil(state.begin(topicID: "A", mount: earlyMount))
        let first = try XCTUnwrap(state.begin(topicID: "A", mount: mounted))
        XCTAssertNil(state.begin(topicID: "A", mount: mounted))
        XCTAssertTrue(state.finish(first, value: "Current lesson", isCancelled: false))
        XCTAssertFalse(state.finish(first, value: "Duplicate stage authorization", isCancelled: false))
        guard case .loaded(let result) = state.outcome(for: "A") else { return XCTFail("Expected lesson") }
        XCTAssertEqual(result, "Current lesson")
    }

    func testOwnBackRevokesFailedReceiptBeforeDisappearance() throws {
        var state = GrammarLessonLoad<String>()
        let mounted = state.activate()
        let failed = try XCTUnwrap(state.begin(topicID: "A", mount: mounted))
        XCTAssertTrue(state.finish(failed, value: nil, isCancelled: false))
        let displayed = try XCTUnwrap(state.failedRequest(for: "A", mount: mounted))
        XCTAssertTrue(state.revoke(mounted))
        // The old button can fire before SwiftUI delivers .onDisappear.
        XCTAssertFalse(state.prepareRetry(for: displayed, topicID: "A", mount: mounted))
        XCTAssertNil(state.begin(topicID: "A", mount: mounted))
        XCTAssertFalse(state.finish(failed, value: "Late success", isCancelled: false))
        XCTAssertFalse(state.revoke(mounted))
        XCTAssertNil(state.mount)
    }

    func testOldTeardownAndCancellationCannotConsumeRemountedSuccess() throws {
        var state = GrammarLessonLoad<String>()
        let previous = state.activate()
        let prior = try XCTUnwrap(state.begin(topicID: "A", mount: previous))
        let current = state.activate()
        let started = try XCTUnwrap(state.begin(topicID: "A", mount: current))
        XCTAssertNotEqual(previous, current)
        XCTAssertFalse(state.revoke(previous))
        XCTAssertFalse(state.revoke(nil))
        XCTAssertFalse(state.finish(prior, value: "Old success", isCancelled: false))
        XCTAssertFalse(state.finish(started, value: "Cancelled success", isCancelled: true))
        guard case .loading = state.outcome(for: "A") else { return XCTFail("Expected current task to wait") }
        XCTAssertTrue(state.finish(started, value: "New success", isCancelled: false))
        guard case .loaded(let result) = state.outcome(for: "A") else { return XCTFail("Expected new lesson") }
        XCTAssertEqual(result, "New success")
        XCTAssertTrue(state.revoke(current))
        XCTAssertNil(state.mount)
    }
}
