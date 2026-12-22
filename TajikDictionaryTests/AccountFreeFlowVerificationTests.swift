import SwiftData
import XCTest
@testable import TajikDictionary

final class AccountFreeFlowVerificationTests: XCTestCase {
    @MainActor
    func testDictionaryLookupEntrySaveAndPracticeFlowWithoutAccountOrLogin() async throws {
        let suite = "test.accountfree.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Fresh settings store has zero account/sync credentials.
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.syncCode, "")
        XCTAssertEqual(settings.studyPlan, .free)
        XCTAssertFalse(settings.hasCompletedPlacement)

        let container = try ModelContainer(
            for: FavoriteItem.self,
            HistoryItem.self,
            FlashcardProgress.self,
            DailyStudyLog.self,
            ErrorEventRecord.self, CoinTransactionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        // 1. Dictionary lookup (no account/login required).
        let repo = try DictionaryRepository(databaseURL: PortableXCTestResources.app("dictionary", ext: "sqlite"))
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

        var hints = WordGameProgressiveHintProgress()
        for tier in [ProgressiveHintTier.category, .collocation, .form] {
            XCTAssertTrue(hints.recordReveal(tier))
            XCTAssertEqual(tier.coinCost, 0)
        }
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: practiceItem.targetAnswer,
            target: practiceItem.targetAnswer, acceptedAnswers: practiceItem.acceptedAnswers), .exact)
        let request = WordGameGradeRequest(
            card: practiceItem.card, isCorrect: true,
            usedHintOrNearMiss: hints.assistanceForGrade(isCorrect: true, existingAssistance: false),
            responseMs: 2000, wasRetriedInRound: false, skill: .production, confidence: nil,
            isCollocation: false, isFormPrompt: true, ratingOverride: nil, sessionID: "account-free",
            actualText: practiceItem.targetAnswer, requireExistingCard: false, requireMatchingFavorite: true, now: .now)
        let ack = try WordGameOwnedWriter.grade(request, container: container, authorize: { true })
        XCTAssertFalse(ack.independentCorrect)
        let read = ModelContext(container)
        let progress = try XCTUnwrap(read.fetch(FetchDescriptor<FlashcardProgress>()).first)
        XCTAssertEqual(progress.entryId, detail.entry.id)
        XCTAssertEqual(progress.productionReps, 0)
        XCTAssertEqual(progress.repetitions, 1)
        XCTAssertEqual(try read.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertEqual(try read.fetchCount(FetchDescriptor<CoinTransactionRecord>()), 0)
        XCTAssertEqual(settings.syncCode, "")
    }
}
