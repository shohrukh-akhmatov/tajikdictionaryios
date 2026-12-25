import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class GrammarProfileBackupExportTests: XCTestCase {
    private func store() throws -> ModelContainer {
        try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testExistingWirePreservesEveryGrammarRecordAndTheMissingDueSentinel() throws {
        let firstContainer = try store(), secondContainer = try store()
        let first = ModelContext(firstContainer), second = ModelContext(secondContainer)
        first.autosaveEnabled = false
        second.autosaveEnabled = false

        let reviewed = Date(timeIntervalSince1970: 1_800_000_000)
        let next = reviewed.addingTimeInterval(86_400)
        let completed = GrammarTopicProgressRecord(topicId: "A1-U01-T01", unitId: "A1-U01", levelId: "A1",
            lessonStageMask: 17, bestScorePct: 90, passed: true, testedOut: false,
            receptiveMastery: 0.75, productiveMastery: 0.5, stabilityDays: 3.5, difficulty: 4.8,
            repetitions: 4, lapses: 1, lastReviewedAt: reviewed, nextReviewAt: next,
            weakTargetsJson: "[\"fixture-target\"]", updatedAt: reviewed)
        let unfinished = GrammarTopicProgressRecord(topicId: "A0-U01-T02", unitId: "A0-U01", levelId: "A0",
            lessonStageMask: 1, updatedAt: reviewed)
        let attempt = GrammarTestAttemptRecord(id: "fixture-attempt", scope: "topic", targetId: completed.topicId,
            scorePct: 90, correctCount: 9, totalCount: 10, passed: true,
            missedTargetsJson: "[\"fixture-target\"]", createdAt: reviewed)
        first.insert(completed)
        first.insert(unfinished)
        first.insert(attempt)
        try first.save()
        second.insert(GrammarTopicProgressRecord(topicId: "other-learner", unitId: "other", levelId: "A2"))
        try second.save()

        let exported = try SettingsStore.grammarBackupRecords(in: ModelContext(firstContainer))
        XCTAssertEqual(exported.topics.count, 2)
        XCTAssertEqual(exported.attempts.count, 1)
        let completeRecord = try XCTUnwrap(exported.topics.first { $0.topicId == completed.topicId })
        XCTAssertEqual(completeRecord, .init(topicId: "A1-U01-T01", unitId: "A1-U01", levelId: "A1",
            lessonStageMask: 17, bestScorePct: 90, passed: true, testedOut: false,
            receptiveMastery: 0.75, productiveMastery: 0.5, stabilityDays: 3.5, difficulty: 4.8,
            repetitions: 4, lapses: 1, lastReviewedAtMs: 1_800_000_000_000,
            nextReviewAtMs: 1_800_086_400_000, weakTargetsJson: "[\"fixture-target\"]",
            updatedAtMs: 1_800_000_000_000))
        let unfinishedRecord = try XCTUnwrap(exported.topics.first { $0.topicId == unfinished.topicId })
        XCTAssertNil(unfinishedRecord.lastReviewedAtMs)
        XCTAssertEqual(unfinishedRecord.nextReviewAtMs, 0)
        XCTAssertEqual(exported.attempts[0], .init(id: "fixture-attempt", scope: "topic",
            targetId: completed.topicId, scorePct: 90, correctCount: 9, totalCount: 10,
            passed: true, missedTargetsJson: "[\"fixture-target\"]", createdAtMs: 1_800_000_000_000))
        XCTAssertEqual(try SettingsStore.grammarBackupRecords(in: ModelContext(secondContainer)).topics
            .map(\.topicId), ["other-learner"])

        // Exercise the existing JSON wire with synthetic in-memory records,
        // never a real profile or a system export/restore operation.
        let fake = LearnerProfile.defaultProfile()
        let entry = FavoritesBackup.ProfileEntryBackup(profile: fake, settings: .init(),
            favorites: [], flashcards: [], dailyLogs: [],
            grammarTopicProgress: exported.topics, grammarTestAttempts: exported.attempts)
        let bytes = try FavoritesBackup.encodeProfiles(profiles: [entry], activeProfileId: fake.id,
            exportedAt: reviewed)
        let wire = try JSONDecoder().decode(FavoritesBackup.MultiProfilePayload.self, from: bytes)
        XCTAssertEqual(wire.profiles.first?.grammarTopicProgress, exported.topics)
        XCTAssertEqual(wire.profiles.first?.grammarTestAttempts, exported.attempts)
    }

    func testProjectionRejectsForeignDeletedDuplicateOrMalformedRows() throws {
        let container = try store()
        let current = ModelContext(container), foreign = ModelContext(container)
        current.autosaveEnabled = false
        foreign.autosaveEnabled = false
        let exact = GrammarTopicProgressRecord(topicId: "exact", unitId: "unit", levelId: "A1")
        let other = GrammarTopicProgressRecord(topicId: "other", unitId: "unit", levelId: "A1")
        let badDate = GrammarTopicProgressRecord(topicId: "bad-date", unitId: "unit", levelId: "A1",
            nextReviewAt: Date(timeIntervalSince1970: 0))
        let malformed = GrammarTopicProgressRecord(topicId: "malformed", unitId: "unit", levelId: "A1",
            receptiveMastery: 2)
        let failedAttempt = GrammarTestAttemptRecord(scope: "topic", targetId: "exact", scorePct: 90,
            correctCount: 2, totalCount: 1, passed: true)
        current.insert(exact)
        foreign.insert(other)
        current.insert(badDate)
        current.insert(malformed)
        current.insert(failedAttempt)

        func project(_ topics: [GrammarTopicProgressRecord], attempts: [GrammarTestAttemptRecord] = []) throws {
            _ = try SettingsStore.projectGrammarBackupRecords(topics: topics, attempts: attempts, context: current)
        }
        XCTAssertNoThrow(try project([exact]))
        XCTAssertThrowsError(try project([exact, other]))
        XCTAssertThrowsError(try project([exact, exact]))
        XCTAssertThrowsError(try project([badDate]))
        XCTAssertThrowsError(try project([malformed]))
        XCTAssertThrowsError(try project([exact], attempts: [failedAttempt]))
        current.delete(exact)
        XCTAssertThrowsError(try project([exact]))
    }

    func testEpochConversionUsesExistingTruncationAndFailsWithoutTrapping() throws {
        let normal = Date(timeIntervalSince1970: 1_800_000_000.1237)
        XCTAssertEqual(try SettingsStore.backupEpochMilliseconds(normal),
            Int64(normal.timeIntervalSince1970 * 1000))
        let beforeEpoch = Date(timeIntervalSince1970: -123.4567)
        XCTAssertEqual(try SettingsStore.backupEpochMilliseconds(beforeEpoch),
            Int64(beforeEpoch.timeIntervalSince1970 * 1000))
        XCTAssertThrowsError(try SettingsStore.backupEpochMilliseconds(Date(timeIntervalSince1970: .greatestFiniteMagnitude)))
        XCTAssertThrowsError(try SettingsStore.backupEpochMilliseconds(Date(timeIntervalSince1970: -Double.greatestFiniteMagnitude)))
    }
}
