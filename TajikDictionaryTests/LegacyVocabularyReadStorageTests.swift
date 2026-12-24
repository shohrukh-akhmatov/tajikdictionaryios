import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class LegacyVocabularyReadStorageTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: FlashcardProgress.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func seed(_ container: ModelContainer) throws -> LegacyVocabularySnapshot {
        let now = Date(timeIntervalSinceReferenceDate: 500)
        let writer = ModelContext(container)
        writer.insert(FlashcardProgress(entryId: 101, lang: "en", headword: "synthetic original", preview: "stored meaning",
            repetitions: 7, intervalDays: 19, easeFactor: 2.7, nextReviewAt: now.addingTimeInterval(100),
            masteryStage: 3, stabilityDays: 32, lapses: 2, lastReviewedAt: now, difficulty: 4.2,
            recognitionReps: 4, productionReps: 3, contextReps: 2, listeningReps: 1))
        try writer.save()
        let reader = ModelContext(container)
        return LegacyVocabularySnapshot(try XCTUnwrap(reader.fetch(FetchDescriptor<FlashcardProgress>()).first))
    }

    func testReadOriginalSnapshotNeverChangesFSRSOrStoredMeaning() throws {
        let store = try container(), expected = try seed(store)
        XCTAssertEqual(LegacyVocabularyReadStorage.read(expected, in: store, current: { true }), expected)
        let next = ModelContext(store)
        let rows = try next.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(LegacyVocabularySnapshot(row), expected)
        XCTAssertEqual(row.masteryStage, 3)
        XCTAssertEqual(row.stabilityDays, 32)
        XCTAssertEqual(row.intervalDays, 19)
        XCTAssertEqual(row.repetitions, 7)
        XCTAssertEqual(row.lapses, 2)
        XCTAssertEqual(row.preview, "stored meaning")
    }

    func testSameNumericIDChangedMeaningOrScheduleAndRevokedOwnerAreHeld() throws {
        let store = try container(), expected = try seed(store)
        let writer = ModelContext(store)
        let row = try XCTUnwrap(writer.fetch(FetchDescriptor<FlashcardProgress>()).first)
        row.preview = "different synthetic meaning"
        try writer.save()
        XCTAssertNil(LegacyVocabularyReadStorage.read(expected, in: store, current: { true }))
        row.preview = "stored meaning"
        row.nextReviewAt = row.nextReviewAt.addingTimeInterval(1)
        try writer.save()
        XCTAssertNil(LegacyVocabularyReadStorage.read(expected, in: store, current: { true }))
        let updated = LegacyVocabularySnapshot(row)
        var calls = 0
        XCTAssertNil(LegacyVocabularyReadStorage.read(updated, in: store, current: {
            calls += 1; return calls == 1
        }))
        XCTAssertEqual(LegacyVocabularyReadStorage.read(updated, in: store, current: { true }), updated)
    }

    func testPresentationRejectsDifferentVisitOwnerAndForeground() throws {
        let store = try container(), row = try seed(store)
        let settings = NSObject(), context = NSObject(), containerID = NSObject()
        let owner = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(containerID)),
            practiceSessionID: UUID(), mode: .tjEn)
        let replaced = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: owner.owner.settingsID,
            profileID: owner.owner.profileID, createdAtMs: owner.owner.createdAtMs, kind: owner.owner.kind,
            activation: UUID(), contextID: owner.owner.contextID, containerID: owner.owner.containerID),
            practiceSessionID: owner.practiceSessionID, mode: owner.mode)
        let visit = UUID()
        let route = LegacyVocabularyPresentation(id: UUID(), owner: owner, visit: visit, row: row)
        XCTAssertTrue(route.matches(owner: owner, visit: visit, row: row, foreground: true))
        XCTAssertFalse(route.matches(owner: replaced, visit: visit, row: row, foreground: true))
        XCTAssertFalse(route.matches(owner: owner, visit: UUID(), row: row, foreground: true))
        XCTAssertFalse(route.matches(owner: owner, visit: visit, row: nil, foreground: true))
        XCTAssertFalse(route.matches(owner: owner, visit: visit, row: row, foreground: false))
    }

    func testSuspendedAndKnownRowsAreNotActiveDueOrWeakPractice() throws {
        let store = try container()
        let writer = ModelContext(store)
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        writer.insert(FlashcardProgress(entryId: 202, lang: "en", headword: "synthetic paused", preview: "stored",
            nextReviewAt: now.addingTimeInterval(-1), masteryStage: 1, stabilityDays: 1, lapses: 2,
            lastReviewedAt: now.addingTimeInterval(-10), isSuspended: true))
        writer.insert(FlashcardProgress(entryId: 203, lang: "en", headword: "synthetic known", preview: "stored",
            nextReviewAt: now.addingTimeInterval(-1), masteryStage: 0, stabilityDays: 0, lapses: 3,
            lastReviewedAt: now.addingTimeInterval(-10), isKnownSkipped: true))
        try writer.save()
        let rows = try ModelContext(store).fetch(FetchDescriptor<FlashcardProgress>()).map(LegacyVocabularySnapshot.init)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { !$0.due(at: now) && !$0.weak(at: now) })
    }

    func testRawKnownAndRawSuspendedStatesNeverBecomeWeakOrDue() throws {
        let store = try container(), writer = ModelContext(store)
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        writer.insert(FlashcardProgress(entryId: 301, lang: "en", headword: "synthetic raw known", preview: "stored",
            nextReviewAt: now.addingTimeInterval(-1), masteryStage: 1, stabilityDays: 1, lapses: 2,
            lastReviewedAt: now.addingTimeInterval(-10), isKnownSkipped: false, vocabState: VocabState.known.rawValue))
        writer.insert(FlashcardProgress(entryId: 302, lang: "en", headword: "synthetic raw suspended", preview: "stored",
            nextReviewAt: now.addingTimeInterval(-1), masteryStage: 1, stabilityDays: 1, lapses: 2,
            lastReviewedAt: now.addingTimeInterval(-10), vocabState: VocabState.suspended.rawValue, isSuspended: false))
        writer.insert(FlashcardProgress(entryId: 303, lang: "en", headword: "synthetic both", preview: "stored",
            nextReviewAt: now.addingTimeInterval(-1), masteryStage: 1, stabilityDays: 1, lapses: 2,
            lastReviewedAt: now.addingTimeInterval(-10), isKnownSkipped: true, vocabState: VocabState.suspended.rawValue))
        try writer.save()
        let rows = try ModelContext(store).fetch(FetchDescriptor<FlashcardProgress>()).map(LegacyVocabularySnapshot.init)
        let known = try XCTUnwrap(rows.first { $0.entryID == 301 })
        let paused = try XCTUnwrap(rows.first { $0.entryID == 302 })
        let both = try XCTUnwrap(rows.first { $0.entryID == 303 })
        XCTAssertTrue(known.known && !known.paused)
        XCTAssertTrue(paused.paused && !paused.known)
        XCTAssertTrue(both.paused && both.known)
        XCTAssertTrue(rows.allSatisfy { !$0.due(at: now) && !$0.weak(at: now) })
        XCTAssertFalse(known.isKnownSkipped)
        XCTAssertFalse(paused.isSuspended)
    }

    func testWeakAndDueRequireActualNonfutureReviewEvidence() throws {
        let store = try container(), writer = ModelContext(store)
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let cases: [(Int64, Date?)] = [(401, nil), (402, now.addingTimeInterval(1)), (403, now.addingTimeInterval(-10))]
        for (id, reviewed) in cases {
            writer.insert(FlashcardProgress(entryId: id, lang: "en", headword: "synthetic", preview: "stored",
                nextReviewAt: now.addingTimeInterval(-1), masteryStage: 1, stabilityDays: 1, lapses: 2,
                lastReviewedAt: reviewed))
        }
        try writer.save()
        let rows = try ModelContext(store).fetch(FetchDescriptor<FlashcardProgress>()).map(LegacyVocabularySnapshot.init)
        for row in rows {
            XCTAssertEqual(row.reviewed(at: now), row.entryID == 403)
            XCTAssertEqual(row.weak(at: now), row.entryID == 403)
            XCTAssertEqual(row.due(at: now), row.entryID == 403)
        }
    }
}
