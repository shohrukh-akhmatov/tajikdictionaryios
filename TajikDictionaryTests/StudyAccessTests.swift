import XCTest
import HarperBridge
@testable import TajikDictionary

final class StudyAccessTests: XCTestCase {
    @MainActor
    func testSentenceQuotaIsAtomicAndPersistsUntilLocalMidnight() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = SettingsStore(defaults: defaults)
        let midnight = Calendar.current.startOfDay(for: .now)
        let before = midnight.addingTimeInterval(-1)
        XCTAssertFalse(first.consume(.sentences, count: 0, now: before))
        XCTAssertTrue(first.consume(.sentences, count: 2, now: before))
        XCTAssertFalse(first.consume(.sentences, count: 2, now: before))
        let second = SettingsStore(defaults: defaults)
        XCTAssertEqual(second.remaining(.sentences, now: before), 1)
        XCTAssertTrue(second.consume(.sentences, now: before))
        XCTAssertFalse(second.consume(.sentences, now: before))
        XCTAssertEqual(second.remaining(.sentences, now: midnight), 3)
    }

    @MainActor
    func testPlanChangesAndReaderQuota() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.adsRemoved = true
        XCTAssertFalse(settings.plusActive)
        for _ in 0..<20 { XCTAssertTrue(settings.consume(.translations)) }
        XCTAssertFalse(settings.consume(.translations))
        XCTAssertEqual(settings.remaining(.sentences), 3)
        XCTAssertFalse(settings.consume(.deepQuestions))
        for plan in [StudyPlan.plus, .pro] {
            settings.studyPlan = plan
            XCTAssertTrue(settings.plusActive)
            XCTAssertTrue(settings.consume(.translations, count: 500))
            XCTAssertTrue(settings.consume(.sentences, count: 500))
        }
        settings.studyPlan = .free
        XCTAssertFalse(settings.consume(.translations))
        XCTAssertEqual(settings.remaining(.sentences), 3)
    }

    @MainActor
    func testProQuestionsChargeOnlyOnSuccess() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        for plan in [StudyPlan.free, .plus] {
            settings.studyPlan = plan
            do {
                _ = try await LocalTutor.ask(settings: settings) { XCTFail("Model ran"); return "answer" }
                XCTFail("Allowed without Pro")
            } catch LocalTutor.Failure.restricted {}
        }
        settings.studyPlan = .pro
        do {
            _ = try await LocalTutor.ask(settings: settings) { throw LocalTutor.Failure.unavailable }
            XCTFail("Expected failure")
        } catch LocalTutor.Failure.unavailable {}
        XCTAssertEqual(settings.remaining(.deepQuestions), 5)
        for _ in 0..<5 {
            let answer = try await LocalTutor.ask(settings: settings) { "reply" }
            XCTAssertEqual(answer, "reply")
        }
        do {
            _ = try await LocalTutor.ask(settings: settings) { XCTFail("Model ran"); return "reply" }
            XCTFail("Allowed sixth question")
        } catch LocalTutor.Failure.restricted {}
    }

    func testProductAndCourseAccess() {
        XCTAssertEqual(PlusProductId.family.plan, .plus)
        XCTAssertEqual(PlusProductId.proMonthly.plan, .pro)
        XCTAssertTrue(PlusProductId.yearly.isUnlocked(in: .pro, adsRemoved: false))
        XCTAssertFalse(PlusProductId.proYearly.isUnlocked(in: .plus, adsRemoved: true))
        XCTAssertFalse(PlusProductId.monthly.isUnlocked(in: .free, adsRemoved: true))
        for scope in ["unit_test", "level_test"] {
            XCTAssertTrue(StudyPlan.free.requiresUpgrade(scope: scope, hasWriting: false))
            XCTAssertFalse(StudyPlan.plus.requiresUpgrade(scope: scope, hasWriting: false))
        }
        for scope in ["practice", "topic_test", "unit_review", "fsrs_review"] {
            XCTAssertFalse(StudyPlan.free.requiresUpgrade(scope: scope, hasWriting: false))
            XCTAssertTrue(StudyPlan.free.requiresUpgrade(scope: scope, hasWriting: true))
            XCTAssertFalse(StudyPlan.pro.requiresUpgrade(scope: scope, hasWriting: true))
        }
    }

    func testSentenceBoundariesAndRules() {
        XCTAssertEqual(SentenceCheck.sentences(in: "  ... ?! 123\n"), [])
        XCTAssertEqual(SentenceCheck.sentences(in: "Dr. Smith paid 4.50! Is he here??\nYes").count, 3)
        XCTAssertEqual(SentenceCheck.sentences(in: "I go. He goes. She goes. We go!").count, 4)
        XCTAssertTrue(SentenceCheck.issues(in: "Yesterday I go to school").contains { $0.id == "yesterday_go" })
        XCTAssertTrue(SentenceCheck.issues(in: "Did she went home").contains { $0.id == "double_past_did" })
        XCTAssertTrue(SentenceCheck.issues(in: "He can goes").contains { $0.id == "modal_base" })
        XCTAssertTrue(SentenceCheck.issues(in: "Does she go to school").isEmpty)
        XCTAssertTrue(SentenceCheck.issues(in: "I went to school yesterday").isEmpty)
    }

    func testHarperCatchesGeneralGrammarSpellingAndJahonRules() {
        XCTAssertTrue(SentenceCheck.issues(in: "This is an test").contains {
            $0.suggestion.lowercased().contains("a")
        })
        XCTAssertFalse(SentenceCheck.issues(in: "I went to the the park").isEmpty)
        XCTAssertTrue(SentenceCheck.issues(in: "She has a beautifull house").contains {
            $0.suggestion.lowercased().contains("beautiful")
        })
        XCTAssertTrue(SentenceCheck.issues(in: "Yesterday I eat bread").contains {
            $0.suggestion.lowercased().contains("ate")
        })
        XCTAssertTrue(SentenceCheck.issues(in: "He play football").contains {
            $0.suggestion.lowercased().contains("plays")
        })
        XCTAssertTrue(SentenceCheck.issues(in: "I have went home").contains {
            $0.suggestion.lowercased().contains("gone")
        })
    }

    func testAsyncGrammarChecksRunOnDedicatedBackgroundThread() async {
        let workerName = await HarperGrammarChecker.runOnGrammarThread {
            Thread.current.name ?? ""
        }
        XCTAssertEqual(workerName, "jahon-harper-grammar")
        let result = await WritingAnalyzer.analyzeAsync(
            text: "This is an test. Yesterday I eat bread.",
            dueWords: [],
            targetWords: []
        )
        XCTAssertTrue(result.issues.contains { $0.suggestion.lowercased().contains("a") })
        XCTAssertTrue(result.issues.contains { $0.suggestion.lowercased().contains("ate") })
    }

    func testReadingIgnoresPrefixAndFuzzySuggestions() {
        let hit = SearchResult(id: 1, language: .english, headword: "books", pos: nil, preview: "китобҳо")
        func result(_ query: String, _ type: SearchMatchType) -> SearchResult? {
            DictionaryRepository.readingHit(SearchOutcome(query: query, results: [hit],
                searchedLanguages: [.english], suggestedMode: nil, matchType: type))
        }
        XCTAssertNil(result("boo", .direct))
        XCTAssertNil(result("boox", .fuzzy))
        XCTAssertEqual(result("Books", .direct), hit)
        XCTAssertEqual(result("book", .stem), hit)
    }

    func testReaderTranslatesUsingBundledDictionary() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "dictionary", withExtension: "sqlite"))
        let repository = try DictionaryRepository(databaseURL: url)
        let word = try await repository.readingTranslation("book", mode: .tjRu)
        XCTAssertEqual(word?.0.entry.language, .english)
        XCTAssertFalse(word?.1.isEmpty ?? true)
        let missing = try await repository.readingTranslation("nonexistentxyzxyz", mode: .tjEn)
        XCTAssertNil(missing)
    }
}
