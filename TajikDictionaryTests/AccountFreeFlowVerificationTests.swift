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

        try context.save()
        let saved = try EntryDetailOwnedWriter.toggleFavorite(
            entryId: hit.id, lang: hit.language.rawValue, headword: hit.headword, preview: preview,
            container: container, authorize: { true })
        XCTAssertEqual(saved, .saved)
        let savedFavorites = try ModelContext(container).fetch(FetchDescriptor<FavoriteItem>())
        XCTAssertEqual(savedFavorites.map(\.entryId), [detail.entry.id])
        let savedCandidates = try await repo.savedPracticeCandidates(savedFavorites.map {
            .init(entryID: $0.entryId, lang: $0.lang, headword: $0.headword, preview: $0.preview)
        }, mode: .tjEn)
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

    func testBothDirectionsOfEveryBundledPair() async throws {
        let repo = try DictionaryRepository()
        let words: [Language: String] = [.tajik: "китоб", .russian: "книга", .english: "book", .uzbek: "kitob"]
        for mode in DictionaryMode.allCases {
            for lang in [mode.base, mode.partner] {
                let query = try XCTUnwrap(words[lang])
                let translation = try XCTUnwrap(words[mode.translationTarget(for: lang)])
                let hits = try await repo.search(query: query, mode: mode)
                let hit = try XCTUnwrap(hits.results.first { $0.headword == query && $0.language == lang }, mode.title)
                XCTAssertTrue(hit.preview.contains(translation), "\(mode.title) \(query) → \(hit.preview)")
                let preview = try await repo.preview(id: hit.id, mode: mode)
                XCTAssertEqual(preview, hit.preview)
                let source = SavedPracticeSource(entryID: hit.id, lang: lang.rawValue, headword: query, preview: preview)
                let cards = try await repo.savedPracticeCandidates([source], mode: mode)
                XCTAssertEqual(cards.first?.savedSource, source)
                XCTAssertEqual(cards.first?.language, mode.base)
            }
        }
    }

    @MainActor
    func testReverseFavoriteSurvivesRestartAndCannotGradeAfterMeaningChanges() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let schema = Schema([FlashcardProgress.self, DailyStudyLog.self, ErrorEventRecord.self, FavoriteItem.self])
        let config = ModelConfiguration(schema: schema, url: dir.appendingPathComponent("user.store"), cloudKitDatabase: .none)
        let repo = try DictionaryRepository()
        let hits = try await repo.search(query: "book", mode: .tjEn)
        let hit = try XCTUnwrap(hits.results.first { $0.headword == "book" && $0.language == .english })
        let source = SavedPracticeSource(entryID: hit.id, lang: hit.language.rawValue,
                                         headword: hit.headword, preview: hit.preview)
        let candidates = try await repo.savedPracticeCandidates([source], mode: .tjEn)
        let card = try XCTUnwrap(candidates.first)
        XCTAssertNotEqual(card.entryId, source.entryID)
        let request = WordGameGradeRequest(
            card: card, isCorrect: true, usedHintOrNearMiss: false,
            responseMs: 2000, wasRetriedInRound: false, skill: .production, confidence: nil,
            isCollocation: false, isFormPrompt: true, ratingOverride: nil, sessionID: "reverse",
            actualText: "book", requireExistingCard: false, requireMatchingFavorite: true, now: .now)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            _ = try EntryDetailOwnedWriter.toggleFavorite(entryId: hit.id, lang: source.lang,
                headword: source.headword, preview: source.preview, container: container, authorize: { true })
            _ = try WordGameOwnedWriter.grade(request, container: container, authorize: { true })
        }

        let reopened = try ModelContainer(for: schema, configurations: [config])
        let context = reopened.mainContext
        let favorite = try XCTUnwrap(context.fetch(FetchDescriptor<FavoriteItem>()).first)
        XCTAssertEqual(favorite.entryId, source.entryID)
        XCTAssertEqual(favorite.preview, source.preview)
        let progress = try XCTUnwrap(context.fetch(FetchDescriptor<FlashcardProgress>()).first)
        XCTAssertEqual(progress.entryId, card.entryId)
        XCTAssertEqual(progress.productionReps, 1)
        let due = progress.nextReviewAt
        favorite.preview = "another sense"
        try context.save()
        let changed = SavedPracticeSource(entryID: hit.id, lang: source.lang, headword: hit.headword, preview: favorite.preview)
        let stale = try await repo.savedPracticeCandidates([changed], mode: .tjEn)
        XCTAssertTrue(stale.isEmpty)
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request, container: reopened, authorize: { true }))
        let fresh = ModelContext(reopened)
        let after = try XCTUnwrap(fresh.fetch(FetchDescriptor<FlashcardProgress>()).first)
        XCTAssertEqual(after.nextReviewAt, due)
        XCTAssertEqual(after.productionReps, 1)
    }
}
