import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class WordGameProgressiveHintProgressTests: XCTestCase {
    func testHintsRequireSequentialUniqueRevealAndResetForNewExercise() {
        var progress = WordGameProgressiveHintProgress()
        XCTAssertFalse(progress.recordReveal(.collocation))
        XCTAssertFalse(progress.recordReveal(.form))
        XCTAssertTrue(progress.recordReveal(.category))
        XCTAssertFalse(progress.recordReveal(.category))
        XCTAssertFalse(progress.recordReveal(.form))
        XCTAssertTrue(progress.recordReveal(.collocation))
        XCTAssertFalse(progress.recordReveal(.collocation))
        XCTAssertTrue(progress.recordReveal(.form))
        XCTAssertFalse(progress.recordReveal(.form))
        XCTAssertEqual(progress.revealedTier, 3)
        progress = WordGameProgressiveHintProgress()
        XCTAssertEqual(progress.revealedTier, 0)
        XCTAssertTrue(progress.canReveal(.category))
    }

    func testEveryRevealedTierMakesCorrectRecallHardButWrongRemainsAgain() {
        var progress = WordGameProgressiveHintProgress()
        func rating(correct: Bool, existing: Bool = false) -> FsrsRating {
            FsrsScheduler.ratingForGameOutcome(
                isCorrect: correct,
                usedHintOrNearMiss: progress.assistanceForGrade(isCorrect: correct, existingAssistance: existing),
                wasRetriedInRound: false
            )
        }
        XCTAssertEqual(rating(correct: true), .good)
        XCTAssertEqual(rating(correct: true, existing: true), .hard)
        for tier in [ProgressiveHintTier.category, .collocation, .form] {
            XCTAssertTrue(progress.recordReveal(tier))
            XCTAssertEqual(rating(correct: true), .hard)
            XCTAssertEqual(rating(correct: false), .again)
        }
        progress = WordGameProgressiveHintProgress()
        XCTAssertEqual(rating(correct: true), .good)
    }
    @MainActor
    func testActualWriterSchedulesAssistedRecallWithoutIndependentSkillCredit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProgressiveHints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema([FlashcardProgress.self, DailyStudyLog.self, ErrorEventRecord.self, FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, url: directory.appendingPathComponent("practice.store"), cloudKitDatabase: .none)
        ])
        let card = WordCardCandidate(entryId: 41, language: .tajik, headword: "word41", preview: "meaning",
                                     pos: nil, frequency: 90, topic: nil, exampleTg: nil, examplePartner: nil,
                                     curriculumRank: 41, clozeEn: "The {{word}}.")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let initial = FsrsState(stabilityDays: 22, difficulty: 5, reps: 4, vocabState: .review,
                                recognitionReps: 2, productionReps: 1, contextReps: 1,
                                listeningReps: 1, formReps: 1, collocationReps: 1)
        let initialReviewed = now.addingTimeInterval(-10 * FsrsScheduler.daySeconds)
        let setup = ModelContext(container)
        setup.autosaveEnabled = false
        let row = FlashcardProgress(entryId: card.entryId, lang: card.language.rawValue,
                                    headword: card.headword, preview: card.preview)
        row.stabilityDays = initial.stabilityDays
        row.difficulty = initial.difficulty
        row.repetitions = initial.reps
        row.vocabState = initial.vocabState.rawValue
        row.lastReviewedAt = initialReviewed
        row.recognitionReps = initial.recognitionReps
        row.productionReps = initial.productionReps
        row.contextReps = initial.contextReps
        row.listeningReps = initial.listeningReps
        row.formReps = initial.formReps
        row.collocationReps = initial.collocationReps
        row.masteryStage = 3
        setup.insert(row)
        try setup.save()

        func request(correct: Bool, assisted: Bool, at: Date) -> WordGameGradeRequest {
            .init(card: card, isCorrect: correct, usedHintOrNearMiss: assisted, responseMs: 2000,
                  wasRetriedInRound: false, skill: .context, confidence: nil,
                  isCollocation: true, isFormPrompt: true, ratingOverride: nil,
                  sessionID: "hint-fixture", actualText: "answer", requireExistingCard: true,
                  requireMatchingFavorite: false, now: at)
        }
        func persisted() throws -> (ModelContext, FlashcardProgress) {
            let read = ModelContext(container)
            return (read, try XCTUnwrap(try read.fetch(FetchDescriptor<FlashcardProgress>()).first))
        }
        let expected = FsrsScheduler.review(current: initial, rating: .hard, elapsedDays: 10, now: now,
            context: ReviewContext(skill: .context, isCollocation: true, isFormPrompt: true,
                                   grantsIndependentSkillEvidence: false))
        _ = try WordGameOwnedWriter.grade(request(correct: true, assisted: true, at: now),
                                           container: container, authorize: { true })
        let (afterRead, after) = try persisted()
        XCTAssertEqual(after.repetitions, initial.reps + 1)
        XCTAssertEqual(after.stabilityDays, expected.state.stabilityDays, accuracy: 0.00001)
        XCTAssertEqual(after.nextReviewAt, expected.nextReviewAt)
        XCTAssertEqual(after.masteryStage, 3)
        XCTAssertEqual(after.vocabState, VocabState.review.rawValue)
        XCTAssertEqual(after.recognitionReps, initial.recognitionReps)
        XCTAssertEqual(after.productionReps, initial.productionReps)
        XCTAssertEqual(after.contextReps, initial.contextReps)
        XCTAssertEqual(after.listeningReps, initial.listeningReps)
        XCTAssertEqual(after.formReps, initial.formReps)
        XCTAssertEqual(after.collocationReps, initial.collocationReps)

        let later = now.addingTimeInterval(FsrsScheduler.daySeconds)
        _ = try WordGameOwnedWriter.grade(request(correct: true, assisted: false, at: later),
                                           container: container, authorize: { true })
        let (unaidedRead, unaided) = try persisted()
        XCTAssertEqual(unaided.contextReps, initial.contextReps + 1)
        XCTAssertEqual(unaided.productionReps, initial.productionReps)
        XCTAssertEqual(unaided.formReps, initial.formReps + 1)
        XCTAssertEqual(unaided.collocationReps, initial.collocationReps + 1)
        XCTAssertEqual(unaided.vocabState, VocabState.known.rawValue)

        _ = try WordGameOwnedWriter.grade(request(correct: false, assisted: true,
                                                   at: later.addingTimeInterval(60)),
                                           container: container, authorize: { true })
        let (wrongRead, wrong) = try persisted()
        XCTAssertEqual(wrong.lapses, 1)
        XCTAssertEqual(wrong.contextReps, initial.contextReps + 1)
        XCTAssertEqual(wrong.vocabState, VocabState.relearning.rawValue)
        withExtendedLifetime((afterRead, unaidedRead, wrongRead)) {}
    }
    func testAssistedProductionIsNotNewIndependentEvidenceAndPreservesPriorKnown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let assisted = ReviewContext(skill: .production, isFormPrompt: true,
                                     grantsIndependentSkillEvidence: false)
        let unaided = ReviewContext(skill: .production, isFormPrompt: true)
        let fresh = FsrsScheduler.review(current: FsrsState(), rating: .hard, elapsedDays: 0, now: now, context: assisted)
        XCTAssertEqual(fresh.state.productionReps, 0)
        XCTAssertEqual(fresh.state.formReps, 0)
        XCTAssertEqual(fresh.state.reps, 1)
        let ordinary = FsrsScheduler.review(current: FsrsState(), rating: .good, elapsedDays: 0, now: now, context: unaided)
        XCTAssertEqual(ordinary.state.productionReps, 1)
        XCTAssertEqual(ordinary.state.formReps, 1)
        let known = FsrsState(stabilityDays: 30, difficulty: 5, reps: 5, vocabState: .known, productionReps: 2, formReps: 2)
        let helpedKnown = FsrsScheduler.review(current: known, rating: .hard, elapsedDays: 5, now: now, context: assisted)
        XCTAssertEqual(helpedKnown.state.vocabState, .known)
        XCTAssertEqual(helpedKnown.state.productionReps, 2)
        XCTAssertEqual(helpedKnown.state.formReps, 2)
    }
}
