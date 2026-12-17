import SwiftData
import XCTest
@testable import TajikDictionary

final class AccountFreeFlowVerificationTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func openBundledRepository() throws -> DictionaryRepository {
        let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite")
            ?? Self.repoRootURL.appendingPathComponent("shared/dist/dictionary.sqlite")
        return try DictionaryRepository(databaseURL: url)
    }

    @MainActor
    func testDictionaryLookupEntrySaveAndPracticeFlowWithoutAccountOrLogin() async throws {
        let suite = "test.accountfree.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Fresh settings store has zero account/sync credentials.
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.syncCode, "")
        XCTAssertEqual(settings.referralCode, "")
        XCTAssertFalse(settings.hasCompletedPlacement)

        let container = try ModelContainer(
            for: FavoriteItem.self,
            HistoryItem.self,
            FlashcardProgress.self,
            DailyStudyLog.self,
            CoinTransactionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        // 1. Dictionary lookup (no account/login required).
        let repo = try openBundledRepository()
        let outcome = try await repo.search(query: "китоб", mode: .tjEn)
        let hit = try XCTUnwrap(outcome.results.first { $0.headword == "китоб" && $0.language == .tajik })

        // 2. Entry detail + learner detail + history log (no account/login required).
        let fetchedDetail = try await repo.detail(id: hit.id, mode: .tjEn)
        let detail = try XCTUnwrap(fetchedDetail)
        XCTAssertEqual(detail.entry.id, hit.id)
        XCTAssertEqual(detail.entry.headword, "китоб")
        let englishTranslations = detail.translations[.english] ?? []
        XCTAssertFalse(englishTranslations.isEmpty)

        let learnerDetail = try await repo.fetchLearnerDetail(entryId: hit.id, baseLang: .english)
        XCTAssertEqual(learnerDetail?.entry.id, hit.id)

        let preview = englishTranslations.prefix(4).map(\.headword).joined(separator: ", ")
        context.insert(HistoryItem(
            entryId: detail.entry.id,
            lang: detail.entry.language.rawValue,
            headword: detail.entry.headword,
            preview: preview
        ))

        // 3. Save entry locally as FavoriteItem (zero account/sync state).
        context.insert(FavoriteItem(
            entryId: detail.entry.id,
            lang: detail.entry.language.rawValue,
            headword: detail.entry.headword,
            preview: preview
        ))
        try context.save()

        let savedFavorites = try context.fetch(FetchDescriptor<FavoriteItem>())
        XCTAssertEqual(savedFavorites.map(\.entryId), [detail.entry.id])

        // 4. Build a practice exercise round from saved words (matching WordGameView .saved source).
        let savedIds = savedFavorites.map(\.entryId)
        let savedCandidates = try await repo.learningCandidates(
            forEntryIds: savedIds,
            mode: .tjEn,
            canonicalizeToTajik: true
        )
        XCTAssertFalse(savedCandidates.isEmpty)

        let distractorPool = try await repo.learningCandidates(topic: nil, mode: .tjEn, limit: 30)
        let queue = WordGameEngine.buildRoundQueue(
            candidates: savedCandidates,
            progressById: [:],
            roundSize: 5
        )
        XCTAssertTrue(queue.contains { $0.entryId == detail.entry.id })

        let roundItems = WordGameEngine.makeRoundItems(
            selected: queue,
            allPool: savedCandidates + distractorPool,
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .tjEn
        )
        let practiceItem = try XCTUnwrap(roundItems.first { $0.card.entryId == detail.entry.id })
        XCTAssertFalse(practiceItem.targetAnswer.isEmpty)
        XCTAssertGreaterThanOrEqual(practiceItem.choices.count, 2)

        // 5. Free category hint works at 0 coins and zero account state.
        let exerciseId = UUID()
        var hintText: String? = nil
        var usedHint = false
        let hintApplied = ZeroWillpowerEngine.applyFreeCategoryHint(
            context: ZeroWillpowerEngine.CategoryHintContext(
                roundFinished: false,
                isAnsweringPhase: true,
                expectedEntryId: practiceItem.id,
                activeEntryId: practiceItem.id,
                expectedChallengeKind: practiceItem.challengeKind,
                activeChallengeKind: practiceItem.challengeKind,
                capturedExerciseId: exerciseId,
                currentExerciseId: exerciseId
            ),
            progressiveHintText: &hintText,
            usedHint: &usedHint,
            posLabel: practiceItem.card.pos?.label,
            topic: practiceItem.card.topic,
            contextSentence: practiceItem.clozePrompt.map { "\($0.prefix)___\($0.suffix)" },
            targetAnswer: practiceItem.buildTarget
        )
        XCTAssertTrue(hintApplied)
        XCTAssertNotNil(hintText)

        // 6. Check typed answer, classify recall evidence, and persist FlashcardProgress + DailyStudyLog locally.
        let checkResult = WordGameEngine.checkTypedAnswer(
            input: practiceItem.targetAnswer,
            target: practiceItem.targetAnswer,
            acceptedAnswers: practiceItem.acceptedAnswers
        )
        XCTAssertEqual(checkResult, .exact)

        let evidence = RecallEvidenceClassifier.classify(
            mode: .typedFirstAttemptUnaided,
            usedHint: false,
            isRetry: false,
            isBlankInput: false
        )
        XCTAssertEqual(evidence?.kind, .unaidedProduction)

        let now = Date(timeIntervalSince1970: 1_731_628_800)
        let (updatedSnapshot, xpAwarded, newlyLearned) = WordGameEngine.evaluateAnswer(
            existing: nil,
            entryId: practiceItem.card.entryId,
            isCorrect: true,
            usedHintOrNearMiss: false,
            responseMs: 2_000,
            wasRetriedInRound: false,
            now: now
        )
        XCTAssertTrue(newlyLearned)
        XCTAssertGreaterThan(xpAwarded, 0)

        let progress = FlashcardProgress(
            entryId: practiceItem.card.entryId,
            lang: practiceItem.card.language.rawValue,
            headword: practiceItem.card.headword,
            preview: practiceItem.card.preview,
            repetitions: updatedSnapshot.repetitions,
            nextReviewAt: updatedSnapshot.nextReviewAt,
            masteryStage: updatedSnapshot.masteryStage,
            stabilityDays: updatedSnapshot.stabilityDays,
            lapses: updatedSnapshot.lapses,
            lastReviewedAt: updatedSnapshot.lastReviewedAt
        )
        context.insert(progress)

        let dayKey = WordGameEngine.dateKey(for: now)
        let dailyLog = try DailyStudyLog.forDay(dayKey, in: context)
        dailyLog.wordsReviewed += 1
        dailyLog.wordsLearned += 1
        dailyLog.xpEarned += xpAwarded
        dailyLog.roundsCompleted += 1
        dailyLog.correctReviews += 1
        try context.save()

        let persistedProgress = try context.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(persistedProgress.count, 1)
        XCTAssertEqual(persistedProgress.first?.entryId, detail.entry.id)
        XCTAssertEqual(persistedProgress.first?.masteryStage, 1)

        let persistedLog = try context.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(persistedLog.first?.wordsReviewed, 1)
        XCTAssertEqual(persistedLog.first?.xpEarned, xpAwarded)
        XCTAssertEqual(settings.syncCode, "")
    }
}
