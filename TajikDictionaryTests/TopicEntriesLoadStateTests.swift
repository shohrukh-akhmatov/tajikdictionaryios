import Foundation
import XCTest
@testable import TajikDictionary

final class TopicEntriesLoadStateTests: XCTestCase {
    private let retained = (0..<5).map { _ in NSObject() }
    private let modeEpoch = UUID(), visit = UUID(), revision = UUID(), ownerEpoch = UUID()

    private func owner(epoch: UUID? = nil, profile: String = "learner") -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(retained[0]), profileID: profile, createdAtMs: 1,
              kind: .adult, activation: epoch ?? ownerEpoch, contextID: ObjectIdentifier(retained[1]),
              containerID: ObjectIdentifier(retained[2]))
    }

    private func context(topic: String = "café", mode: DictionaryMode = .tjEn,
                         modeEpoch: UUID? = nil, repo: Int = 3,
                         owner: WordGameMountedOwner? = nil) -> TopicEntriesContext {
        .init(topicBytes: Array(topic.utf8), repositoryID: ObjectIdentifier(retained[repo]),
              mode: mode, modeActivation: modeEpoch ?? self.modeEpoch, owner: owner)
    }

    private func receipt(context: TopicEntriesContext? = nil, visit: UUID? = nil,
                         revision: UUID? = nil) -> TopicEntriesReadReceipt {
        .init(context: context ?? self.context(), visit: visit ?? self.visit, revision: revision ?? self.revision)
    }

    private func row(id: Int64 = 7, language: Language = .tajik, word: String = "калима",
                     preview: String = "café") -> SearchResult {
        .init(id: id, language: language, headword: word, pos: nil, preview: preview)
    }

    func testTopicModeRepositoryOwnerVisitAndRetryChangesCannotAdoptOldRows() throws {
        let original = receipt(context: context(owner: owner()))
        let changed: [TopicEntriesReadReceipt?] = [
            nil, receipt(context: context(topic: "cafe\u{301}", owner: owner())),
            receipt(context: context(mode: .tjRu, owner: owner())),
            receipt(context: context(modeEpoch: UUID(), owner: owner())),
            receipt(context: context(repo: 4, owner: owner())),
            receipt(context: context(owner: owner(epoch: UUID()))),
            receipt(context: original.context, visit: UUID()),
            receipt(context: original.context, revision: UUID())
        ]
        for current in changed {
            var state = TopicEntriesLoadState()
            let attempt = try XCTUnwrap(state.begin(original, current: original))
            XCTAssertFalse(state.finish(original, attempt: attempt, current: current, result: [row()], cancelled: false))
            if let current {
                XCTAssertNil(state.rows(for: current))
                XCTAssertFalse(state.admits(row(), expected: original, current: current))
            }
        }
    }

    func testEmptyIsReadyFailureIsDistinctAndRetryRejectsLateResult() throws {
        let original = receipt()
        var state = TopicEntriesLoadState()
        let first = try XCTUnwrap(state.begin(original, current: original))
        XCTAssertEqual(state.status(for: original), .loading)
        XCTAssertTrue(state.finish(original, attempt: first, current: original, result: nil, cancelled: false))
        XCTAssertEqual(state.status(for: original), .failed)
        XCTAssertNil(state.rows(for: original))
        XCTAssertNil(state.begin(original, current: original))
        let retry = receipt(revision: UUID())
        state.retire()
        let next = try XCTUnwrap(state.begin(retry, current: retry))
        XCTAssertFalse(state.finish(original, attempt: first, current: retry, result: [row()], cancelled: false))
        XCTAssertTrue(state.finish(retry, attempt: next, current: retry, result: [], cancelled: false))
        XCTAssertEqual(state.status(for: retry), .ready)
        XCTAssertEqual(state.rows(for: retry), [])
        XCTAssertFalse(state.admits(row(), expected: retry, current: retry))
    }

    func testExactUniquePublicRowIsNavigableWithoutOwnerButNoStaleSelection() throws {
        let expected = receipt()
        var state = TopicEntriesLoadState()
        let result = row()
        let first = try XCTUnwrap(state.begin(expected, current: expected))
        XCTAssertTrue(state.finish(expected, attempt: first, current: expected, result: [result], cancelled: false))
        XCTAssertTrue(state.admits(result, expected: expected, current: expected))
        XCTAssertFalse(state.admits(row(language: .english), expected: expected, current: expected))
        XCTAssertFalse(state.admits(row(word: "other"), expected: expected, current: expected))
        XCTAssertFalse(state.admits(row(preview: "cafe\u{301}"), expected: expected, current: expected))
        let selected = TopicEntrySelection(context: expected.context, entryID: result.id)
        XCTAssertTrue(selected.matches(current: expected.context))
        XCTAssertFalse(selected.matches(current: context(modeEpoch: UUID())))
        XCTAssertFalse(selected.matches(current: context(topic: "other")))
        XCTAssertFalse(selected.matches(current: context(repo: 4)))
        XCTAssertFalse(selected.matches(current: context(owner: owner())))
        state.retire()
        XCTAssertFalse(state.admits(result, expected: expected, current: expected))

        let successor = receipt(revision: UUID())
        let second = try XCTUnwrap(state.begin(successor, current: successor))
        XCTAssertTrue(state.finish(successor, attempt: second, current: successor, result: [result, result], cancelled: false))
        XCTAssertFalse(state.admits(result, expected: successor, current: successor))
    }
    func testOwnerAdmissionRequiresExactProfileBytesAndProvenRegistry() {
        let exact = owner(profile: "cafe\u{301}")
        XCTAssertTrue(TopicEntriesContext.admitsOwner(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "cafe\u{301}", registryAdmitted: true))
        XCTAssertFalse(TopicEntriesContext.admitsOwner(exact, mountedProfileID: "café",
            activeProfileID: "cafe\u{301}", registryAdmitted: true))
        XCTAssertFalse(TopicEntriesContext.admitsOwner(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "café", registryAdmitted: true))
        XCTAssertFalse(TopicEntriesContext.admitsOwner(exact, mountedProfileID: "cafe\u{301}",
            activeProfileID: "cafe\u{301}", registryAdmitted: false))
    }

    func testOldCanceledAttemptCannotMarkSameReceiptSuccessorFailed() throws {
        let original = receipt()
        var state = TopicEntriesLoadState()
        let first = try XCTUnwrap(state.begin(original, current: original))
        XCTAssertFalse(state.finish(original, attempt: first, current: original, result: nil, cancelled: true))
        let successor = try XCTUnwrap(state.begin(original, current: original))
        XCTAssertNotEqual(first, successor)
        XCTAssertFalse(state.finish(original, attempt: first, current: original, result: nil, cancelled: false))
        XCTAssertFalse(state.finish(original, attempt: first, current: original, result: nil, cancelled: true))
        XCTAssertEqual(state.status(for: original), .loading)
        XCTAssertTrue(state.finish(original, attempt: successor, current: original, result: [row()], cancelled: false))
        XCTAssertEqual(state.rows(for: original), [row()])
    }
}
