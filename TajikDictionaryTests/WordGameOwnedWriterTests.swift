import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

/// Invokes the actual production writer, not a duplicate model implementation.
/// The injected failure is before save; it cannot prove native save-throw behavior
/// or refresh of a mounted @Query. Use only these temporary file-backed stores.
@MainActor
final class WordGameOwnedWriterTests: XCTestCase {
    private enum Abort: Error { case beforeSave }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func card(_ id: Int64, preview: String = "meaning") -> WordCardCandidate {
        WordCardCandidate(entryId: id, language: .tajik, headword: "word\(id)",
                          preview: preview, pos: nil, frequency: 90, topic: nil,
                          exampleTg: nil, examplePartner: nil, curriculumRank: Int(id),
                          clozeEn: "The {{word}}.")
    }

    private func request(_ card: WordCardCandidate, correct: Bool = false,
                         existing: Bool = false, favorite: Bool = false) -> WordGameGradeRequest {
        .init(card: card, isCorrect: correct, usedHintOrNearMiss: false, responseMs: 2000,
              wasRetriedInRound: false, skill: .production, confidence: nil,
              isCollocation: false, isFormPrompt: true, ratingOverride: nil,
              sessionID: "fixture-round", actualText: "attempt",
              requireExistingCard: existing, requireMatchingFavorite: favorite, now: now)
    }

    func testAssistedRetryGuessAndExplicitHardNeverEarnIndependentCredit() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        for index in 0..<4 {
            let grade = WordGameGradeRequest(card: card(Int64(index + 1)), isCorrect: true,
                usedHintOrNearMiss: index == 0, responseMs: 2000, wasRetriedInRound: index == 1,
                skill: .production, confidence: index == 2 ? .guessed : nil, isCollocation: true,
                isFormPrompt: true, ratingOverride: index == 3 ? .hard : .easy,
                sessionID: "assist", actualText: "", requireExistingCard: false,
                requireMatchingFavorite: false, now: now)
            let ack = try WordGameOwnedWriter.grade(grade, container: container, authorize: { true })
            XCTAssertFalse(ack.newlyLearned)
        }
        let context = reader(container)
        let rows = try context.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(rows.count, 4)
        let hard = FsrsScheduler.review(current: FsrsState(), rating: .hard, elapsedDays: 0,
            now: now, context: ReviewContext(skill: .production, grantsIndependentSkillEvidence: false))
        for row in rows {
            XCTAssertEqual(row.stabilityDays, hard.state.stabilityDays, accuracy: 0.00001)
            XCTAssertEqual(row.productionReps + row.formReps + row.collocationReps, 0)
        }
        let day = try XCTUnwrap(try context.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(day.wordsReviewed, 4)
        XCTAssertEqual(day.wordsLearned, 0)
        XCTAssertEqual(day.correctReviews, 0)
    }

    func testFractionalDateGradeReadbackRetainsExactPersistedTimeAndFSRSValues() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let candidate = card(57)
        let fractional = now.addingTimeInterval(0.123456789)
        let request = WordGameGradeRequest(card: candidate, isCorrect: true,
            usedHintOrNearMiss: false, responseMs: 2000, wasRetriedInRound: false,
            skill: .production, confidence: nil, isCollocation: false, isFormPrompt: true,
            ratingOverride: .good, sessionID: "fixture-round", actualText: "",
            requireExistingCard: false, requireMatchingFavorite: false, now: fractional)
        _ = try WordGameOwnedWriter.grade(request, container: container, authorize: { true })
        let persisted = try XCTUnwrap(try reader(container).fetch(FetchDescriptor<FlashcardProgress>()).first)
        let fsrs = FsrsScheduler.review(current: FsrsState(), rating: .good, elapsedDays: 0,
            now: fractional, context: ReviewContext(skill: .production, isFormPrompt: true,
                                                     grantsIndependentSkillEvidence: true))
        XCTAssertEqual(persisted.lastReviewedAt, fractional)
        XCTAssertEqual(persisted.nextReviewAt, fsrs.nextReviewAt)
        XCTAssertEqual(persisted.stabilityDays, fsrs.state.stabilityDays)
        XCTAssertEqual(persisted.difficulty, fsrs.state.difficulty)
        XCTAssertEqual(persisted.intervalDays, max(1, fsrs.intervalDays))
    }

    func testTransientReadbackFailureRecoversOnlyAnExactCommittedGradeWithoutAnotherWrite() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        var readAttempts: [Int] = []
        var staged = 0
        _ = try WordGameOwnedWriter.grade(request(card(58)), container: container, authorize: { true },
            beforeSave: { staged += 1 }, beforeReadback: { attempt in
                readAttempts.append(attempt)
                if attempt == 0 { throw Abort.beforeSave }
            })
        XCTAssertEqual(readAttempts, [0, 1])
        XCTAssertEqual(staged, 1)
        let fresh = reader(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).count, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).count, 1)
    }

    func testTimestampMismatchNeverBecomesApproximateSuccessAndNeverRegrades() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        var readAttempts: [Int] = []
        var staged = 0
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request(card(59), correct: true),
            container: container, authorize: { true }, beforeSave: { staged += 1 },
            beforeReadback: { attempt in
                readAttempts.append(attempt)
                if attempt == 0 {
                    let external = self.reader(container)
                    let row = try XCTUnwrap(try external.fetch(FetchDescriptor<FlashcardProgress>()).first)
                    row.nextReviewAt = row.nextReviewAt.addingTimeInterval(0.00001)
                    try external.save()
                }
            })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .saveUnconfirmed)
        }
        XCTAssertEqual(readAttempts, [0, 1])
        XCTAssertEqual(staged, 1)
        let fresh = reader(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).count, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first?.correctReviews, 1)
    }

    func testOwnerLossAfterSaveIsUnconfirmedAndOriginalGradeRemains() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        var checks = 0
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request(card(55), correct: true),
            container: container, authorize: { checks += 1; return checks <= 2 })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .saveUnconfirmed)
        }
        let log = try XCTUnwrap(try reader(container).fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(log.wordsReviewed, 1)
    }

    private func makeContainer(_ url: URL) throws -> ModelContainer {
        let schema = Schema([FlashcardProgress.self, DailyStudyLog.self, ErrorEventRecord.self, FavoriteItem.self])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        ])
    }

    private func fileURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WordGameWriter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory.appendingPathComponent("practice.store")
    }

    private func reader(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func assertEmpty(_ container: ModelContainer, file: StaticString = #filePath, line: UInt = #line) throws {
        let context = reader(container)
        XCTAssertTrue(try context.fetch(FetchDescriptor<FlashcardProgress>()).isEmpty, file: file, line: line)
        XCTAssertTrue(try context.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty, file: file, line: line)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ErrorEventRecord>()).isEmpty, file: file, line: line)
    }

    func testNewGradePersistsCardDailyAndErrorWithoutSavingUnrelatedMountedEdit() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let candidate = card(41)
        let expected = WordGameEngine.evaluateAnswer(existing: nil, entryId: 41, isCorrect: false,
            usedHintOrNearMiss: false, responseMs: 2000, wasRetriedInRound: false, now: now)
        do {
            let container = try makeContainer(url)
            let mounted = container.mainContext
            mounted.autosaveEnabled = false
            let unrelated = FavoriteItem(entryId: 99, lang: "en", headword: "other", preview: "committed")
            mounted.insert(unrelated)
            try mounted.save()
            unrelated.preview = "pending"
            let ack = try WordGameOwnedWriter.grade(request(candidate), container: container, authorize: { true })
            XCTAssertEqual(ack.xpAwarded, expected.1)
            XCTAssertEqual(ack.newlyLearned, expected.2)
            XCTAssertTrue(mounted.hasChanges)
            XCTAssertEqual(unrelated.preview, "pending")
            let fresh = reader(container)
            let row = try XCTUnwrap(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).first)
            XCTAssertEqual(row.entryId, 41)
            XCTAssertEqual(row.headword, candidate.headword)
            XCTAssertEqual(row.preview, candidate.preview)
            let day = try XCTUnwrap(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first)
            XCTAssertEqual(day.wordsReviewed, 1)
            XCTAssertEqual(day.xpEarned, ack.xpAwarded)
            XCTAssertEqual(day.correctReviews, 0)
            XCTAssertEqual(day.studySeconds, 2)
            XCTAssertEqual(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).map(\.sessionId), ["fixture-round"])
            XCTAssertEqual(try fresh.fetch(FetchDescriptor<FavoriteItem>()).first?.preview, "committed")
            mounted.rollback()
        }
        let durable = reader(try makeContainer(url))
        XCTAssertEqual(try durable.fetch(FetchDescriptor<FlashcardProgress>()).map(\.entryId), [41])
        XCTAssertEqual(try durable.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertEqual(try durable.fetch(FetchDescriptor<ErrorEventRecord>()).count, 1)
        XCTAssertEqual(try durable.fetch(FetchDescriptor<FavoriteItem>()).first?.preview, "committed")
    }

    func testExistingExactDisplayPreservesIdentityAndDuplicateAuthorizationDenied() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        let candidate = card(42)
        mounted.insert(FlashcardProgress(entryId: 42, lang: candidate.language.rawValue,
                                        headword: candidate.headword, preview: candidate.preview))
        try mounted.save()
        var allowed = true
        let grade = request(candidate, correct: true, existing: true)
        let ack = try WordGameOwnedWriter.grade(grade, container: container, authorize: { allowed })
        allowed = false // The mounted exercise consumes authority only after acknowledgement.
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(grade, container: container, authorize: { allowed })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        let fresh = reader(container)
        let rows = try fresh.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.lang, candidate.language.rawValue)
        XCTAssertEqual(rows.first?.headword, candidate.headword)
        XCTAssertEqual(rows.first?.preview, candidate.preview)
        let log = try XCTUnwrap(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(log.wordsReviewed, 1)
        XCTAssertEqual(log.correctReviews, 1)
        XCTAssertEqual(log.xpEarned, ack.xpAwarded)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).isEmpty)
    }

    func testAbortedOrStaleGradeCommitsNothingAndDefinitelyUnattemptedCanRetry() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let candidate = request(card(43))
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(candidate, container: container, authorize: { false })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(candidate, container: container, authorize: { true },
            beforeSave: { throw Abort.beforeSave })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        try assertEmpty(container)
        var current = true
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(candidate, container: container, authorize: { current },
            beforeSave: { current = false })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        try assertEmpty(container)
        current = true
        _ = try WordGameOwnedWriter.grade(candidate, container: container, authorize: { current })
        let fresh = reader(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).count, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).count, 1)
    }

    func testUnknownPriorityMismatchedIdentitySuspendedAndSavedRouteFailClosed() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        mounted.insert(FlashcardProgress(entryId: 44, lang: "tg", headword: "word44", preview: "old meaning"))
        mounted.insert(FlashcardProgress(entryId: 45, lang: "tg", headword: "word45", preview: "meaning", isSuspended: true))
        mounted.insert(FavoriteItem(entryId: 46, lang: "tg", headword: "word46", preview: "different meaning"))
        try mounted.save()
        for rejected in [request(card(44)), request(card(45)), request(card(46), favorite: true),
                         request(card(47), existing: true), request(card(48, preview: ""))] {
            XCTAssertThrowsError(try WordGameOwnedWriter.grade(rejected, container: container, authorize: { true })) {
                XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
            }
        }
        let fresh = reader(container)
        let rows = try fresh.fetch(FetchDescriptor<FlashcardProgress>()).sorted { $0.entryId < $1.entryId }
        XCTAssertEqual(rows.map(\.entryId), [44, 45])
        XCTAssertEqual(rows.first?.preview, "old meaning")
        XCTAssertEqual(rows.last?.isSuspended, true)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FavoriteItem>()).first?.preview, "different meaning")
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).isEmpty)
    }

    func testRoundAdmitsOnlyActuallyWritableIdentityWithoutOverwritingLegacyOrOtherPair() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        // Same raw Tajik entry ID, another mode's preview. Existing progress
        // is not an authorization to change its meaning in the new pair.
        mounted.insert(FlashcardProgress(entryId: 70, lang: "tg", headword: "word70", preview: "meaning in prior pair",
                                        repetitions: 2, lastReviewedAt: now.addingTimeInterval(-86_400)))
        mounted.insert(FlashcardProgress(entryId: 71, lang: "tg", headword: "word71", preview: "meaning"))
        mounted.insert(FlashcardProgress(entryId: 72, lang: "tg", headword: "word72", preview: "meaning", isSuspended: true))
        mounted.insert(FlashcardProgress(entryId: 73, lang: "ru", headword: "word73", preview: "meaning"))
        mounted.insert(FavoriteItem(entryId: 74, lang: "tg", headword: "word74", preview: "old favorite"))
        try mounted.save()
        let read = reader(container)
        let rows = try read.fetch(FetchDescriptor<FlashcardProgress>())
        let favorites = try read.fetch(FetchDescriptor<FavoriteItem>()).map {
            SavedPracticeSource(entryID: $0.entryId, lang: $0.lang, headword: $0.headword, preview: $0.preview)
        }
        let captured = try WordGameRoundReadSnapshot(progress: rows.map(\.snapshot),
            storageIdentities: rows.map { WordGameStoredProgressIdentity($0) },
            favorites: favorites, completedRounds: 0, startOffset: 0)
        let normal = WordGameStorageRequirements(existing: false, favorite: false)
        let requiresExisting = WordGameStorageRequirements(existing: true, favorite: false)
        let requiresFavorite = WordGameStorageRequirements(existing: false, favorite: true)
        let wrongPair = card(70)
        let eligibleOld = card(71)
        let new = card(75)
        XCTAssertFalse(captured.canPersist(wrongPair, requirements: normal))
        XCTAssertTrue(captured.canPersist(card(70, preview: "meaning in prior pair"), requirements: normal))
        XCTAssertTrue(captured.canPersist(eligibleOld, requirements: requiresExisting))
        XCTAssertFalse(captured.canPersist(card(72), requirements: normal))
        XCTAssertFalse(captured.canPersist(card(73), requirements: normal))
        XCTAssertFalse(captured.canPersist(card(74), requirements: requiresFavorite))
        XCTAssertFalse(captured.canPersist(new, requirements: requiresExisting))
        XCTAssertTrue(captured.canPersist(new, requirements: normal))
        let eligible = [wrongPair, eligibleOld, card(72), card(73), new].filter {
            captured.canPersist($0, requirements: normal)
        }
        XCTAssertEqual(eligible.map(\.entryId), [71, 75])
        XCTAssertFalse(WordGameRoundReadSnapshot.exactPriorityAdmission(requested: [70, 71],
            ordered: [wrongPair, eligibleOld], admitted: [eligibleOld]))
        XCTAssertFalse(WordGameRoundReadSnapshot.exactPriorityAdmission(requested: [70, 71],
            ordered: [eligibleOld], admitted: [eligibleOld]))
        XCTAssertFalse(WordGameRoundReadSnapshot.exactPriorityAdmission(requested: [71, 71],
            ordered: [eligibleOld, eligibleOld], admitted: [eligibleOld, eligibleOld]))
        XCTAssertTrue(WordGameRoundReadSnapshot.exactPriorityAdmission(requested: [71, 75],
            ordered: eligible, admitted: eligible))
        let composed = "café"
        let decomposed = "cafe" + String(UnicodeScalar(0x301)!)
        XCTAssertEqual(composed, decomposed)
        XCTAssertFalse(WordGameStoredProgressIdentity(entryID: 76, lang: "tg", headword:"word76",
            preview: composed, suspended:false).matches(card(76, preview: decomposed)))
        for candidate in eligible {
            _ = try WordGameOwnedWriter.grade(request(candidate, correct: true), container: container,
                                               authorize: { true })
        }
        // The original unsafe card remains exactly as before; writer still
        // fails closed if a stale candidate somehow reaches the write boundary.
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request(wrongPair, correct: true),
            container: container, authorize: { true })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        let durable = reader(container)
        let persisted = try durable.fetch(FetchDescriptor<FlashcardProgress>())
        let legacy = try XCTUnwrap(persisted.first { $0.entryId == 70 })
        XCTAssertEqual(legacy.preview, "meaning in prior pair")
        XCTAssertEqual(legacy.repetitions, 2)
        XCTAssertEqual(persisted.filter { $0.entryId == 75 }.count, 1)
        XCTAssertEqual(try durable.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 2)
        XCTAssertEqual(try durable.fetch(FetchDescriptor<FavoriteItem>()).first?.preview, "old favorite")

        // An existing-on-load or newly acknowledged card cannot be silently
        // recreated if the exact row disappears before a later answer.
        let previouslyAcknowledged = try XCTUnwrap(persisted.first { $0.entryId == 75 })
        durable.delete(previouslyAcknowledged)
        try durable.save()
        let subsequent = normal.requiringExistingForCaptured(true)
        XCTAssertTrue(subsequent.existing)
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request(new, correct: true, existing: subsequent.existing),
            container: container, authorize: { true })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        XCTAssertFalse(try reader(container).fetch(FetchDescriptor<FlashcardProgress>()).contains { $0.entryId == 75 })
        XCTAssertEqual(try reader(container).fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 2)
    }

    func testRoundBonusSeparateACKDoesNotEraseCommittedGradeOnAbort() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let ack = try WordGameOwnedWriter.grade(request(card(49), correct: true), container: container, authorize: { true })
        XCTAssertThrowsError(try WordGameOwnedWriter.completeRound(now: now, container: container, authorize: { true },
            beforeSave: { throw Abort.beforeSave })) {
            XCTAssertEqual($0 as? WordGameOwnedWriteError, .notAttempted)
        }
        let beforeReader = reader(container)
        let before = try XCTUnwrap(try beforeReader.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(before.wordsReviewed, 1)
        XCTAssertEqual(before.xpEarned, ack.xpAwarded)
        XCTAssertEqual(before.roundsCompleted, 0)
        var rewardAvailable = true
        let snapshot = try WordGameOwnedWriter.completeRound(now: now, container: container, authorize: { rewardAvailable })
        rewardAvailable = false // The original reward receipt is released only after ACK.
        XCTAssertEqual(snapshot.logs.first?.roundsCompleted, 1)
        XCTAssertEqual(snapshot.logs.first?.xpEarned, ack.xpAwarded + 20)
        XCTAssertThrowsError(try WordGameOwnedWriter.completeRound(now: now, container: container, authorize: { rewardAvailable }))
        let afterReader = reader(container)
        let after = try XCTUnwrap(try afterReader.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(after.roundsCompleted, 1)
        XCTAssertEqual(after.xpEarned, ack.xpAwarded + 20)
        XCTAssertEqual(after.wordsReviewed, 1)
    }

    func testKnownSkipAcknowledgedAndDoesNotWriteReviewCredit() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        try WordGameOwnedWriter.markKnown(card(50), now: now, requireExisting: false, requireFavorite: false,
                                         container: container, authorize: { true })
        let fresh = reader(container)
        let known = try XCTUnwrap(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).first)
        XCTAssertTrue(known.isKnownSkipped)
        XCTAssertEqual(known.repetitions, 0)
        XCTAssertNil(known.lastReviewedAt)
        XCTAssertEqual(known.masteryStage, 4)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<ErrorEventRecord>()).isEmpty)
    }

    func testErrorCapRetainsActualNewEvent() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        for index in 0..<500 {
            mounted.insert(ErrorEventRecord(category: "old", source: "fixture",
                itemId: "\(index)", sessionId: "old-\(index)", expectedText: "", actualText: "",
                createdAt: now.addingTimeInterval(Double(index - 500))))
        }
        try mounted.save()
        _ = try WordGameOwnedWriter.grade(request(card(51)), container: container, authorize: { true })
        let fresh = reader(container)
        let errors = try fresh.fetch(FetchDescriptor<ErrorEventRecord>())
        XCTAssertEqual(errors.count, 500)
        XCTAssertTrue(errors.contains { $0.sessionId == "fixture-round" })
        XCTAssertFalse(errors.contains { $0.sessionId == "old-0" })
    }

    /// AUTHORED / UNRUN on Windows (no xcodebuild/swiftc). Run via Xcode on macOS.
    func testAllThreeProgressiveHintsAreFreeAssistedMapsToHardAndReceptiveIsDistinctFromRecall() throws {
        XCTAssertEqual(ProgressiveHintTier.category.coinCost, 0)
        XCTAssertEqual(ProgressiveHintTier.collocation.coinCost, 0)
        XCTAssertEqual(ProgressiveHintTier.form.coinCost, 0)

        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)

        // Assisted correct recall maps to .hard and withholds independent credit.
        var hints = WordGameProgressiveHintProgress()
        XCTAssertTrue(hints.recordReveal(.category))
        XCTAssertTrue(hints.recordReveal(.collocation))
        XCTAssertTrue(hints.recordReveal(.form))
        let assistedReq = WordGameGradeRequest(
            card: card(60), isCorrect: true,
            usedHintOrNearMiss: hints.assistanceForGrade(isCorrect: true, existingAssistance: false),
            responseMs: 2000, wasRetriedInRound: false, skill: .production,
            confidence: nil, isCollocation: false, isFormPrompt: true, ratingOverride: nil,
            sessionID: "hint-free-check", actualText: "", requireExistingCard: false,
            requireMatchingFavorite: false, now: now
        )
        let assistedAck = try WordGameOwnedWriter.grade(assistedReq, container: container, authorize: { true })
        XCTAssertFalse(assistedAck.independentCorrect)
        XCTAssertFalse(assistedAck.newlyLearned)

        // Receptive (.recognition) vs independent recall (.production) update distinct counters.
        let receptiveReq = WordGameGradeRequest(
            card: card(61), isCorrect: true, usedHintOrNearMiss: false, responseMs: 2000,
            wasRetriedInRound: false, skill: .recognition, confidence: nil,
            isCollocation: false, isFormPrompt: false, ratingOverride: nil,
            sessionID: "receptive-check", actualText: "", requireExistingCard: false,
            requireMatchingFavorite: false, now: now
        )
        let recallReq = WordGameGradeRequest(
            card: card(62), isCorrect: true, usedHintOrNearMiss: false, responseMs: 2000,
            wasRetriedInRound: false, skill: .production, confidence: nil,
            isCollocation: false, isFormPrompt: true, ratingOverride: nil,
            sessionID: "recall-check", actualText: "", requireExistingCard: false,
            requireMatchingFavorite: false, now: now
        )
        _ = try WordGameOwnedWriter.grade(receptiveReq, container: container, authorize: { true })
        _ = try WordGameOwnedWriter.grade(recallReq, container: container, authorize: { true })

        let fresh = reader(container)
        let rows = try fresh.fetch(FetchDescriptor<FlashcardProgress>()).sorted { $0.entryId < $1.entryId }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].productionReps, 0) // assisted
        XCTAssertEqual(rows[1].recognitionReps, 1) // receptive only
        XCTAssertEqual(rows[1].productionReps, 0)
        XCTAssertEqual(rows[2].recognitionReps, 0)
        XCTAssertEqual(rows[2].productionReps, 1) // independent recall
    }

    /// AUTHORED / UNRUN on Windows (no xcodebuild/swiftc). Run via Xcode on macOS.
    func testMissedDaysApplyZeroPenaltyToScheduleAndCardMastery() throws {
        let initial = FsrsState(
            stabilityDays: 10.0, difficulty: 5.0, reps: 3, lapses: 0,
            vocabState: .review, recognitionReps: 2, productionReps: 1
        )
        let onTime = FsrsScheduler.review(
            current: initial, rating: .good, elapsedDays: 10.0, now: now,
            context: ReviewContext(skill: .production)
        )
        let afterMissedDays = FsrsScheduler.review(
            current: initial, rating: .good, elapsedDays: 45.0, now: now,
            context: ReviewContext(skill: .production)
        )
        // Missing days must never add a lapse or penalize stability/reps on successful recall.
        XCTAssertEqual(afterMissedDays.state.lapses, 0)
        XCTAssertEqual(afterMissedDays.state.reps, initial.reps + 1)
        XCTAssertGreaterThanOrEqual(afterMissedDays.state.stabilityDays, onTime.state.stabilityDays)

        let cardSnap = WordProgressSnapshot(
            entryId: 77, masteryStage: 4, stabilityDays: 30.0, repetitions: 6,
            lapses: 0, lastReviewedAt: now.addingTimeInterval(-30 * FsrsScheduler.daySeconds),
            nextReviewAt: now.addingTimeInterval(-20 * FsrsScheduler.daySeconds),
            isKnownSkipped: false
        )
        let oldLog = DailyStudySnapshot(
            dateKey: WordGameEngine.dateKey(for: now.addingTimeInterval(-30 * FsrsScheduler.daySeconds)),
            wordsReviewed: 5, wordsLearned: 2, xpEarned: 50, roundsCompleted: 1
        )
        let summary = try XCTUnwrap(WordGameEngine.computeSummary(
            progress: [cardSnap], logs: [oldLog], dailyGoal: 10, now: now
        ))
        XCTAssertEqual(summary.masteredCount, 1)
        XCTAssertEqual(summary.totalXp, 50)
    }
}
