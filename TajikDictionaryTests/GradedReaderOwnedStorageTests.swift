import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class GradedReaderOwnedStorageTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: ChunkCardRecord.self, GradedStoryProgressRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func phrase() throws -> GradedPhraseSelection {
        try XCTUnwrap(GradedPhraseSelection.capture(storyID: "synthetic", prose: "We read small books today.", start: 1, end: 2))
    }

    private func questions() -> [GradedStoryQuestion] {
        [.init(id: "q1", prompt: "Question 1", options: ["A", "B"], answerIndex: 0, explanation: "A"),
         .init(id: "q2", prompt: "Question 2", options: ["A", "B"], answerIndex: 1, explanation: "B")]
    }

    func testPhraseSelectionUsesExactContiguousTokenSpanAndContainingSentence() throws {
        let selected = try phrase()
        XCTAssertEqual(selected.phrase, "read small")
        XCTAssertEqual(selected.contextSentence, "We read small books today.")
        XCTAssertTrue(GradedPhraseSelection.tokenMatches(prose: "We read small books today.", index: 1, raw: "read"))
        XCTAssertFalse(GradedPhraseSelection.tokenMatches(prose: "We read small books today.", index: 1, raw: "small"))
        XCTAssertNil(GradedPhraseSelection.capture(storyID: "synthetic", prose: "We read small books today.", start: 1, end: 1))
        XCTAssertNil(GradedPhraseSelection.capture(storyID: "synthetic", prose: "We read small books. They study.", start: 3, end: 4))
        XCTAssertNil(GradedPhraseSelection.capture(storyID: "synthetic", prose: "We read small books today really.", start: 0, end: 5))
    }

    func testOversizedInterveningTokenAndEnclosingSentenceCannotBeSaved() throws {
        let giant = String(repeating: "é", count: 2001)
        let prose = "We " + giant + " read small books."
        guard case .oversized = GradedPhraseSelection.captureResult(storyID: "synthetic", prose: prose, start: 0, end: 2)
        else { return XCTFail("Oversized selected span must be explicitly unavailable") }
        guard case .oversized = GradedPhraseSelection.captureResult(storyID: "synthetic", prose: prose, start: 2, end: 3)
        else { return XCTFail("Oversized enclosing sentence must be explicitly unavailable") }
        XCTAssertNil(GradedPhraseSelection.capture(storyID: "synthetic", prose: prose, start: 2, end: 3))
        XCTAssertTrue(GradedPhraseSelection.tokenMatches(prose: prose, index: 2, raw: "read"))
        XCTAssertFalse(GradedPhraseSelection.tokenMatches(prose: prose, index: 1, raw: giant))
        XCTAssertNil(GradedPhraseSelection.capture(storyID: "synthetic", prose: prose, start: Int.min, end: Int.max))
        let store = try container()
        XCTAssertEqual(try ModelContext(store).fetchCount(FetchDescriptor<ChunkCardRecord>()), 0)
    }

    func testNewPhraseHasNoInventedBaseOrTranslationAndExistingScheduleIsPreserved() throws {
        let store = try container(), selection = try phrase()
        let now = Date(timeIntervalSinceReferenceDate: 500)
        XCTAssertEqual(GradedReaderOwnedStorage.savePhrase(selection, in: store, now: now, current: { true }), .committed)
        let context = ModelContext(store)
        let row = try XCTUnwrap(context.fetch(FetchDescriptor<ChunkCardRecord>()).first)
        XCTAssertEqual(row.phrase, selection.phrase)
        XCTAssertEqual(row.contextSentence, selection.contextSentence)
        XCTAssertNil(row.baseEntryId)
        XCTAssertTrue(row.translationL1.isEmpty)
        XCTAssertEqual(row.sourceId, selection.storyID)
        row.reps = 5
        row.stabilityDays = 17
        row.dueAt = now.addingTimeInterval(50)
        row.baseEntryId = 123
        row.translationL1 = "synthetic existing translation"
        try context.save()
        XCTAssertEqual(GradedReaderOwnedStorage.savePhrase(selection, in: store, now: now, current: { true }), .alreadyPresent)
        let read = ModelContext(store)
        let rows = try read.fetch(FetchDescriptor<ChunkCardRecord>())
        let preserved = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(preserved.reps, 5)
        XCTAssertEqual(preserved.stabilityDays, 17)
        XCTAssertEqual(preserved.dueAt, now.addingTimeInterval(50))
        XCTAssertEqual(preserved.baseEntryId, 123)
        XCTAssertEqual(preserved.translationL1, "synthetic existing translation")
    }

    func testNormalizedKeyCollisionDoesNotOverwriteExistingCard() throws {
        let store = try container(), selection = try phrase()
        let context = ModelContext(store)
        context.insert(ChunkCardRecord(phrase: selection.phrase, normalizedKey: TextNormalizer.searchKey(selection.phrase),
            baseEntryId: 456, contextSentence: "A different source sentence.", translationL1: "existing",
            sourceType: "graded_reader", sourceId: "different-story", reps: 7))
        try context.save()
        XCTAssertEqual(GradedReaderOwnedStorage.savePhrase(selection, in: store, current: { true }), .unavailable)
        let rows = try ModelContext(store).fetch(FetchDescriptor<ChunkCardRecord>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.sourceId, "different-story")
        XCTAssertEqual(rows.first?.reps, 7)
        XCTAssertEqual(rows.first?.baseEntryId, 456)
    }

    func testRevokedBeforeSaveAndUnconfirmedPostSaveAreNotSuccess() throws {
        let selection = try phrase()
        let before = try container()
        var calls = 0
        XCTAssertEqual(GradedReaderOwnedStorage.savePhrase(selection, in: before, current: {
            calls += 1; return calls < 3
        }), .unavailable)
        XCTAssertTrue(try ModelContext(before).fetch(FetchDescriptor<ChunkCardRecord>()).isEmpty)
        let after = try container()
        calls = 0
        XCTAssertEqual(GradedReaderOwnedStorage.savePhrase(selection, in: after, current: {
            calls += 1; return calls < 4
        }), .unconfirmed)
        // The local save may have committed; the caller must not retry blindly.
        XCTAssertEqual(try ModelContext(after).fetch(FetchDescriptor<ChunkCardRecord>()).count, 1)
    }

    func testQuizEvidenceRequiresEveryDistinctValidQuestionAndAnswer() {
        let qs = questions()
        XCTAssertEqual(GradedQuizEvidence.calculate(questions: qs, answers: ["q1": 0, "q2": 0])?.score, 50)
        XCTAssertNil(GradedQuizEvidence.calculate(questions: qs, answers: ["q1": 0]))
        XCTAssertNil(GradedQuizEvidence.calculate(questions: qs, answers: ["q1": 0, "q2": 2]))
        XCTAssertNil(GradedQuizEvidence.calculate(questions: qs, answers: ["q1": 0, "other": 1]))
        XCTAssertNil(GradedQuizEvidence.calculate(questions: [qs[0], qs[0]], answers: ["q1": 0, "other": 1]))
        var changed = qs
        changed[0].answerIndex = 1
        XCTAssertFalse(GradedQuizEvidence.sameQuestions(qs, changed))
    }

    func testQuizDurableReadbackPreservesBestScoreAndDownloadedAudio() throws {
        let store = try container()
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let existing = ModelContext(store)
        existing.insert(GradedStoryProgressRecord(storyId: "synthetic", completed: true,
            comprehensionScore: 90, lastReadAt: now.addingTimeInterval(-10), audioDownloaded: true))
        try existing.save()
        XCTAssertEqual(GradedReaderOwnedStorage.saveQuiz(storyID: "synthetic", questions: questions(),
            answers: ["q1": 0, "q2": 0], in: store, now: now, current: { true }), .committed)
        let rows = try ModelContext(store).fetch(FetchDescriptor<GradedStoryProgressRecord>())
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(row.completed)
        XCTAssertEqual(row.comprehensionScore, 90)
        XCTAssertEqual(row.lastReadAt, now)
        XCTAssertTrue(row.audioDownloaded)
        XCTAssertEqual(GradedReaderOwnedStorage.saveQuiz(storyID: "synthetic", questions: questions(),
            answers: ["q1": 0], in: store, now: now, current: { true }), .unavailable)
    }
}
