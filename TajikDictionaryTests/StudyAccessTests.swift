import CryptoKit
import XCTest
import HarperBridge
@testable import TajikDictionary

final class StudyAccessTests: XCTestCase {
    @MainActor
    func testDailyGoalOptionsPreserveStoredLegacyAndCustomGoals() throws {
        let ladder = [5, 10, 15, 25, 35, 50]
        for goal in ladder {
            XCTAssertEqual(SettingsStore.dailyGoalOptions(current: goal), ladder)
        }
        XCTAssertEqual(SettingsStore.dailyGoalOptions(current: 20), [5, 10, 15, 20, 25, 35, 50])
        XCTAssertEqual(SettingsStore.dailyGoalOptions(current: 17), [5, 10, 15, 17, 25, 35, 50])
        XCTAssertEqual(SettingsStore.dailyGoalOptions(current: 0), ladder)

        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.dailyGoal = 20
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.dailyGoal, 20)
        XCTAssertTrue(SettingsStore.dailyGoalOptions(current: restored.dailyGoal).contains(20))
        restored.dailyGoal = 17
        XCTAssertEqual(SettingsStore(defaults: defaults).dailyGoal, 17)
        restored.dailyGoal = 50
        XCTAssertEqual(SettingsStore(defaults: defaults).dailyGoal, 50)
        XCTAssertEqual(SettingsStore.dailyGoalOptions(current: restored.dailyGoal), ladder)
    }

    @MainActor
    func testSprinterPaceCapsAtFiftyAndKeepsRoundingAndFloor() {
        let expectations = [
            (0, 50), (1, 50), (2, 50), (3, 40), (4, 30), (8, 15),
            (14, 9), (30, 5), (-10, 50), (Int.max, 5)
        ]
        for (days, expected) in expectations {
            XCTAssertEqual(SettingsStore.sprinterDailyPace(daysLeft: days), expected)
        }
    }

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
    func testWritingFeedbackDailyAllowanceIsIndependentAndPersists() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let midnight = Calendar.current.startOfDay(for: .now)
        let before = midnight.addingTimeInterval(-1)
        let settings = SettingsStore(defaults: defaults)
        for plan in [StudyPlan.free, .adFree] {
            settings.studyPlan = plan
            XCTAssertEqual(StudyAllowance.writingFeedback.limit(for: plan), 10)
        }
        XCTAssertEqual(settings.remaining(.writingFeedback, now: before), 10)
        for _ in 0..<10 { XCTAssertTrue(settings.consume(.writingFeedback, now: before)) }
        XCTAssertFalse(settings.consume(.writingFeedback, now: before))
        XCTAssertEqual(settings.remaining(.translations, now: before), 20)
        XCTAssertEqual(settings.remaining(.sentences, now: before), 3)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.remaining(.writingFeedback, now: before), 0)
        for plan in [StudyPlan.plus, .pro] {
            restored.studyPlan = plan
            XCTAssertNil(restored.remaining(.writingFeedback, now: before))
            XCTAssertTrue(restored.consume(.writingFeedback, count: 500, now: before))
        }
        restored.studyPlan = .free
        XCTAssertEqual(restored.remaining(.writingFeedback, now: before), 0)
        XCTAssertEqual(restored.remaining(.writingFeedback, now: midnight), 10)
        XCTAssertTrue(restored.consume(.writingFeedback, now: midnight))
        XCTAssertEqual(restored.remaining(.writingFeedback, now: midnight), 9)
    }

    @MainActor
    func testMalformedFeatureAllowanceDoesNotTrapOrSpendExistingCorruptBytes() throws {
        let suite = "quota-corrupt-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date.now
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let key = "study_daily_usage_v1"
        defaults.set(["day": day, "writingFeedback": Int.min, "sentences": 1,
                      "translations": "invalid", "futureMetadata": Data([7])] as [String: Any], forKey: key)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.allowanceStorageUnavailable(.writingFeedback, now: now))
        XCTAssertEqual(settings.remaining(.writingFeedback, now: now), 0)
        XCTAssertFalse(settings.consume(.writingFeedback, now: now))
        XCTAssertEqual(defaults.dictionary(forKey: key)?["writingFeedback"] as? Int, Int.min)
        XCTAssertTrue(settings.allowanceStorageUnavailable(.translations, now: now))
        XCTAssertFalse(settings.consume(.translations, now: now))
        XCTAssertFalse(settings.allowanceStorageUnavailable(.sentences, now: now))
        XCTAssertEqual(settings.remaining(.sentences, now: now), 2)
        XCTAssertTrue(settings.consume(.sentences, count: 2, now: now))
        XCTAssertFalse(settings.consume(.sentences, now: now))
        let stored = try XCTUnwrap(defaults.dictionary(forKey: key))
        XCTAssertEqual(stored["writingFeedback"] as? Int, Int.min)
        XCTAssertEqual(stored["translations"] as? String, "invalid")
        XCTAssertEqual(stored["futureMetadata"] as? Data, Data([7]))
        XCTAssertEqual(stored["sentences"] as? Int, 3)
    }

    @MainActor
    func testPriorValidDayResetsValidCountersButNeverRepairsCorruptSibling() throws {
        let suite = "quota-prior-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date.now
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let key = "study_daily_usage_v1"
        defaults.set(["day": day - 86_400, "writingFeedback": -1, "sentences": 3,
                      "translations": 20] as [String: Any], forKey: key)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.remaining(.sentences, now: now), 3)
        XCTAssertTrue(settings.consume(.sentences, count: 3, now: now))
        XCTAssertEqual(settings.remaining(.sentences, now: now), 0)
        XCTAssertEqual(settings.remaining(.translations, now: now), 20)
        XCTAssertTrue(settings.allowanceStorageUnavailable(.writingFeedback, now: now))
        XCTAssertFalse(settings.consume(.writingFeedback, now: now))
        XCTAssertEqual(defaults.dictionary(forKey: key)?["writingFeedback"] as? Int, -1)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["day"] as? Int, day)
    }

    @MainActor
    func testMalformedWholeAllowanceAndBackwardDayHoldLimitedOnly() throws {
        let suite = "quota-shape-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "study_daily_usage_v1"
        defaults.set("unknown legacy bytes", forKey: key)
        let malformed = SettingsStore(defaults: defaults)
        XCTAssertTrue(malformed.allowanceStorageUnavailable(.sentences))
        XCTAssertFalse(malformed.consume(.sentences))
        XCTAssertEqual(defaults.string(forKey: key), "unknown legacy bytes")
        malformed.studyPlan = .plus
        XCTAssertFalse(malformed.allowanceStorageUnavailable(.sentences))
        XCTAssertNil(malformed.remaining(.sentences))
        XCTAssertTrue(malformed.consume(.sentences, count: Int.max))
        XCTAssertEqual(defaults.string(forKey: key), "unknown legacy bytes")

        let now = Date.now
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        defaults.set(["day": day + 86_400, "sentences": 2], forKey: key)
        let rolledBack = SettingsStore(defaults: defaults)
        XCTAssertTrue(rolledBack.allowanceStorageUnavailable(.sentences, now: now))
        XCTAssertFalse(rolledBack.consume(.sentences, now: now))
        XCTAssertEqual(defaults.dictionary(forKey: key)?["sentences"] as? Int, 2)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["day"] as? Int, day + 86_400)
    }

    @MainActor
    func testQuotaRejectsBoolAndFloatingCountersAndSaturatesHugePositiveCount() throws {
        let suite = "quota-types-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date.now
        let day = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        let key = "study_daily_usage_v1"
        defaults.set(["day": day, "writingFeedback": true, "translations": 1.25,
                      "sentences": Int.max] as [String: Any], forKey: key)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.allowanceStorageUnavailable(.writingFeedback, now: now))
        XCTAssertTrue(settings.allowanceStorageUnavailable(.translations, now: now))
        XCTAssertFalse(settings.allowanceStorageUnavailable(.sentences, now: now))
        XCTAssertEqual(settings.remaining(.sentences, now: now), 0)
        XCTAssertFalse(settings.consume(.sentences, count: Int.max, now: now))
        XCTAssertEqual(defaults.dictionary(forKey: key)?["writingFeedback"] as? Bool, true)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["translations"] as? Double, 1.25)
        XCTAssertEqual(defaults.dictionary(forKey: key)?["sentences"] as? Int, Int.max)
    }

    @MainActor
    func testOneProfileUntilProAndSafeDowngrade() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let primary = settings.activeProfile.id
        for plan in [StudyPlan.free, .adFree, .plus] {
            settings.studyPlan = plan
            XCTAssertNil(settings.addProfile(name: "Second", avatar: "", colorHex: ""))
        }
        settings.studyPlan = .pro
        let second = try XCTUnwrap(settings.addProfile(name: "Second", avatar: "", colorHex: ""))
        settings.studyPlan = .plus
        settings.switchProfile(to: primary)
        XCTAssertEqual(settings.activeProfile.id, second.id)
        XCTAssertEqual(settings.profiles.count, 2)
        settings.studyPlan = .pro
        settings.switchProfile(to: primary)
        XCTAssertEqual(settings.activeProfile.id, primary)
    }

    @MainActor
    func testSingleProfileRestoreUsesActiveSlot() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.studyPlan = .plus
        let primary = settings.activeProfile.id
        var incoming = settings.activeProfile
        incoming.id = "external"
        incoming.name = "Imported"
        let restored = settings.upsertImportedProfile(incoming,
            settingsBackup: .init(studyMode: DictionaryMode.tjEn.rawValue, dailyGoal: 10), makeActive: true)
        XCTAssertEqual(restored?.id, primary)
        XCTAssertEqual(settings.activeProfile.name, "Imported")
        XCTAssertEqual(settings.profiles.count, 1)
    }

    func testProductAndCourseAccess() {
        XCTAssertEqual(PlusProductId.family.plan, .pro)
        XCTAssertEqual(PlusProductId.adFreeMonthly.plan, .adFree)
        XCTAssertEqual(StudyAllowance.sentences.limit(for: .adFree), 3)
        XCTAssertEqual(StudyAllowance.translations.limit(for: .adFree), 20)
        XCTAssertFalse(StudyPlan.adFree.requiresUpgrade(scope: "unit_test", hasWriting: false))
        XCTAssertEqual(PlusProductId.proMonthly.plan, .pro)
        XCTAssertTrue(PlusProductId.yearly.isUnlocked(in: .pro, adsRemoved: false))
        XCTAssertFalse(PlusProductId.proYearly.isUnlocked(in: .plus, adsRemoved: true))
        XCTAssertFalse(PlusProductId.monthly.isUnlocked(in: .free, adsRemoved: true))
        for scope in ["topic_test", "unit_test", "level_test"] {
            for plan in [StudyPlan.free, .adFree, .plus, .pro] {
                XCTAssertFalse(plan.requiresUpgrade(scope: scope, hasWriting: false))
                XCTAssertFalse(plan.requiresUpgrade(scope: scope, hasWriting: true))
            }
        }
        for scope in ["practice", "unit_review", "fsrs_review"] {
            XCTAssertFalse(StudyPlan.free.requiresUpgrade(scope: scope, hasWriting: false))
            XCTAssertTrue(StudyPlan.free.requiresUpgrade(scope: scope, hasWriting: true))
            XCTAssertFalse(StudyPlan.pro.requiresUpgrade(scope: scope, hasWriting: true))
        }
    }

    func testOfflineWrittenFeedbackUsesHarper() async {
        for action in ["grammar_write_coach", "roleplay"] {
            let result = await SupabaseSyncClient.shared.offlineStudyFeedback(
                action: action, headword: "house", targetLang: "en", baseLang: "tg",
                pos: nil, translations: [], example: nil, learnerLevel: "A2", learnerGoal: "everyday",
                userInput: "She has a beautifull house."
            )
            XCTAssertTrue(result.text.contains("→ beautiful"))
        }
    }

    func testSentenceBoundariesAndRules() {
        XCTAssertEqual(SentenceCheck.sentences(in: "  ... ?! 123\n"), [])
        XCTAssertEqual(SentenceCheck.sentences(in: "Dr. Smith paid 4.50! Is he here??\nYes").count, 3)
        XCTAssertEqual(SentenceCheck.sentences(in: "I go. He goes. She goes. We go!").count, 4)
        XCTAssertTrue(SentenceCheck.issues(in: "Yesterday I go to school").contains { $0.id == "yesterday_go" })
        XCTAssertTrue(SentenceCheck.issues(in: "Did she went home").contains { $0.id == "double_past_did" })
        XCTAssertTrue(SentenceCheck.issues(in: "He can goes").contains { $0.id == "modal_base" })
        XCTAssertTrue(SentenceCheck.issues(in: "Does she go to school?").isEmpty)
        XCTAssertTrue(SentenceCheck.issues(in: "I went to school yesterday.").isEmpty)
        XCTAssertTrue(SentenceCheck.issues(in: "Does she go to school").contains { $0.id == "terminal_punct" })
        XCTAssertTrue(SentenceCheck.issues(in: "I went to school yesterday").contains { $0.id == "terminal_punct" })
    }

    func testHarperCatchesGeneralGrammarSpellingAndJahonRules() {
        XCTAssertTrue(SentenceCheck.issues(in: "This is an test").contains {
            $0.suggestion.lowercased().contains("a")
        })
        XCTAssertFalse(SentenceCheck.issues(in: "I went to the the park").isEmpty)
        let missingPunctuationAndSpelling = SentenceCheck.issues(in: "She has a beautifull house")
        XCTAssertTrue(missingPunctuationAndSpelling.contains { $0.id == "terminal_punct" })
        XCTAssertTrue(missingPunctuationAndSpelling.contains {
            $0.suggestion.lowercased().contains("beautiful")
        })
        XCTAssertTrue(SentenceCheck.issues(in: "She has a beautifull house.").contains {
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
                searchedLanguages: [.english], suggestedMode: nil, matchType: type), mode: .tjEn)
        }
        XCTAssertNil(result("boo", .direct))
        XCTAssertNil(result("boox", .fuzzy))
        XCTAssertEqual(result("Books", .direct), hit)
        XCTAssertEqual(result("book", .stem), hit)
    }

    func testReaderTranslatesUsingBundledDictionary() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "dictionary", withExtension: "sqlite"))
        let repository = try DictionaryRepository(databaseURL: url)
        let word = try await repository.readingTranslation("book", mode: .tjEn)
        XCTAssertEqual(word?.0.entry.language, .english)
        XCTAssertFalse(word?.1.isEmpty ?? true)
        XCTAssertFalse(word?.0.translations[.tajik]?.isEmpty ?? true)
        let outOfPair = try await repository.readingTranslation("book", mode: .tjRu)
        XCTAssertNil(outOfPair)
        let missing = try await repository.readingTranslation("nonexistentxyzxyz", mode: .tjEn)
        XCTAssertNil(missing)
    }
}

extension StudyAccessTests {
    func testLocalMilestonesAreDistinctAndSurviveRoundTrips() throws {
        let cal = PracticeMilestones.calendar
        let monday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        var state = PracticeMilestones(day: PracticeMilestones.localDay(monday), goal: 5)
        for offset in [0, 2, 4] {
            let date = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: monday))
            for id in 1...5 {
                state.record(now: date.addingTimeInterval(Double(id)), id: Int64(id), unaided: id <= 4, target: 5)
            }
            state = try JSONDecoder().decode(PracticeMilestones.self, from: JSONEncoder().encode(state))
            if offset < 4 { XCTAssertEqual(state.until, .distantPast) }
        }
        let friday = try XCTUnwrap(cal.date(byAdding: .day, value: 4, to: monday))
        XCTAssertEqual(state.until, friday.addingTimeInterval(86_401))
        XCTAssertNil(state.suggestion(now: friday, target: 5))
        var consecutive = PracticeMilestones(day: PracticeMilestones.localDay(monday), goal: 5)
        for offset in 0..<3 {
            let date = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: monday))
            for id in 1...5 { consecutive.record(now: date, id: Int64(id), unaided: id <= 4, target: 5) }
        }
        let wednesday = try XCTUnwrap(cal.date(byAdding: .day, value: 2, to: monday))
        XCTAssertEqual(consecutive.suggestion(now: wednesday, target: 5), 10)
        XCTAssertNil(state.suggestion(now: friday, target: 10))
        let previous = state
        state.record(now: friday.addingTimeInterval(100), id: 5, unaided: true, target: 5)
        state.record(now: monday, id: 6, unaided: true, target: 5)
        XCTAssertEqual(state, previous)
        for id in 6...49 {
            state.record(now: friday.addingTimeInterval(Double(id)), id: Int64(id), unaided: true, target: 5)
        }
        XCTAssertEqual(state.until, previous.until)
        state.record(now: friday.addingTimeInterval(50), id: 50, unaided: true, target: 5)
        let full = state
        XCTAssertEqual(full.until, friday.addingTimeInterval(86_450))
        state.record(now: friday.addingTimeInterval(51), id: 51, unaided: true, target: 5)
        XCTAssertEqual(state, full)
        state.record(now: try XCTUnwrap(cal.date(byAdding: .day, value: 7, to: monday)),
                     id: 1, unaided: true, target: 5)
        XCTAssertEqual(state.weekDays, 1)
        XCTAssertEqual(state.until, full.until)
    }

    func testMissedTargetsSuggestLowerGoalWithoutChangingIt() throws {
        let cal = PracticeMilestones.calendar
        let first = cal.startOfDay(for: Date())
        var state = PracticeMilestones(day: PracticeMilestones.localDay(first), goal: 15)
        for offset in 0..<3 {
            let date = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: first))
            state.record(now: date, id: 1, unaided: true, target: 15)
        }
        let third = try XCTUnwrap(cal.date(byAdding: .day, value: 2, to: first))
        XCTAssertEqual(state.suggestion(now: third, target: 15), 10)
        XCTAssertEqual(state.goal, 15)
        XCTAssertNil(state.suggestion(now: first, target: 15))
    }

    func testPendingReceiptJournalReplaysIdempotentlyAndGatesCrossActivity() throws {
        let cal = PracticeMilestones.calendar
        let monday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12)))
        let nowMs = Int64((monday.timeIntervalSince1970 * 1000.0).rounded(.down))
        let dayKey = PracticeMilestones.localDayKey(monday)
        let weekKey = PracticeMilestones.isoWeekKey(monday)

        var state = PracticeMilestones(day: PracticeMilestones.localDay(monday), goal: 5)
        let wg = QualifiedPracticeReceipt(receiptID: "wg-1", activityKind: .wordGame, ownerID: "guest",
                                          itemID: 10, unaided: true, completedAtEpochMs: nowMs,
                                          localDayKey: dayKey, isoWeekKey: weekKey)
        let lu = QualifiedPracticeReceipt(receiptID: "lu-2", activityKind: .lookupToUse, ownerID: "guest",
                                          itemID: 11, unaided: true, completedAtEpochMs: nowMs + 1000,
                                          localDayKey: dayKey, isoWeekKey: weekKey)
        let unverified = QualifiedPracticeReceipt(receiptID: "g-bad", activityKind: .grammar, ownerID: "guest",
                                                  itemID: 12, unaided: true, completedAtEpochMs: nowMs + 2000,
                                                  localDayKey: dayKey, isoWeekKey: weekKey, verifiedDurable: false)
        let wrongOwner = QualifiedPracticeReceipt(receiptID: "f-wrong", activityKind: .fluency, ownerID: "other",
                                                  itemID: 13, unaided: true, completedAtEpochMs: nowMs + 2000,
                                                  localDayKey: dayKey, isoWeekKey: weekKey)
        state.enqueuePendingReceipt(wg, expectedOwnerID: "guest")
        state.enqueuePendingReceipt(wg, expectedOwnerID: "guest")
        state.enqueuePendingReceipt(lu, expectedOwnerID: "guest")
        state.enqueuePendingReceipt(unverified, expectedOwnerID: "guest")
        state.enqueuePendingReceipt(wrongOwner, expectedOwnerID: "guest")
        XCTAssertEqual(state.pendingReceipts.count, 2)

        state = try JSONDecoder().decode(PracticeMilestones.self, from: JSONEncoder().encode(state))
        state.replayPendingReceipts(expectedOwnerID: "guest", target: 5, observedAt: monday.addingTimeInterval(2))
        XCTAssertTrue(state.pendingReceipts.isEmpty)
        XCTAssertEqual(state.items, Set([10, 11]))
        XCTAssertFalse(state.applyQualifiedReceipt(wg, expectedOwnerID: "guest", target: 5))
    }

    func testBackwardClockSkewAndMissedSessionsVsDaysAndChildInvariance() throws {
        let cal = PracticeMilestones.calendar
        let monday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12)))
        var state = PracticeMilestones(day: PracticeMilestones.localDay(monday), goal: 15)
        for offset in [0, 2, 4] {
            let date = try XCTUnwrap(cal.date(byAdding: .day, value: offset, to: monday))
            state.record(now: date, id: Int64(offset + 1), unaided: true, target: 15)
        }
        let expiryMs = Int64((state.until.timeIntervalSince1970 * 1000.0).rounded(.down))
        XCTAssertTrue(state.isGrantActive(nowEpochMs: expiryMs - 1))
        XCTAssertFalse(state.isGrantActive(nowEpochMs: expiryMs))
        state.observeClock(nowEpochMs: expiryMs)

        // Rolled-back clock cannot re-grant or extend expiry.
        let rolledBack = Date(timeIntervalSince1970: Double(expiryMs - 86_400_000) / 1000.0)
        let before = state
        state.record(now: rolledBack, id: 99, unaided: true, target: 15)
        XCTAssertEqual(state, before)
        XCTAssertFalse(state.isGrantActive(nowEpochMs: expiryMs - 86_400_000))

        // Missed calendar days vs missed planned sessions (observeCalendarDays is idempotent).
        let later = try XCTUnwrap(cal.date(byAdding: .day, value: 8, to: monday))
        state.observeCalendarDays(now: later)
        XCTAssertGreaterThanOrEqual(state.missedDays, 3)
        let missedAfterFirst = state.missedDays
        state.observeCalendarDays(now: later)
        XCTAssertEqual(state.missedDays, missedAfterFirst)
        XCTAssertEqual(state.missedSessions, 0)
        XCTAssertNil(state.missedSessionsSuggestion())

        let laterMs = Int64((later.timeIntervalSince1970 * 1000.0).rounded(.down))
        for i in 1...3 { state.recordMissedPlannedSession(nowEpochMs: laterMs + Int64(i * 1000)) }
        XCTAssertEqual(state.missedSessionsSuggestion(), 10)
        XCTAssertFalse(state.applyConsentedGoalChange(10, userConsented: false))
        XCTAssertFalse(state.applyConsentedGoalChange(12, userConsented: true))
        XCTAssertTrue(state.applyConsentedGoalChange(10, userConsented: true))
        XCTAssertEqual(state.goal, 10)

        let fresh = PracticeMilestones(day: PracticeMilestones.localDay(monday), goal: 5)
        XCTAssertTrue(fresh.isEffectiveAdFree(nowEpochMs: 1000, isChild: true, hasPaidAdFree: false))
        XCTAssertFalse(fresh.isEffectiveAdFree(nowEpochMs: 1000, isChild: false, hasPaidAdFree: false))
    }

    func testDecodesLegacySevenFieldMilestonesJsonAndRoundTripsExtendedFields() throws {
        let cal = PracticeMilestones.calendar
        let monday = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        let civilDay = PracticeMilestones.localDay(monday)
        let encoder = JSONEncoder()
        let legacyDict: [String: Any] = [
            "day": civilDay.timeIntervalSinceReferenceDate,
            "weekDays": 1,
            "until": Date.distantPast.timeIntervalSinceReferenceDate,
            "items": [1],
            "independent": 1,
            "goal": 5,
            "previous": []
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyDict)
        let decodedLegacy = try JSONDecoder().decode(PracticeMilestones.self, from: legacyData)
        XCTAssertEqual(decodedLegacy.goal, 5)
        XCTAssertEqual(decodedLegacy.lastObservedEpochMs, 0)
        XCTAssertEqual(decodedLegacy.missedSessions, 0)
        XCTAssertTrue(decodedLegacy.appliedReceiptIDs.isEmpty)

        var extended = decodedLegacy
        extended.recordMissedPlannedSession(nowEpochMs: 1_766_300_000_000)
        let roundTripped = try JSONDecoder().decode(PracticeMilestones.self, from: try encoder.encode(extended))
        XCTAssertEqual(roundTripped, extended)
    }

    @MainActor
    func testMilestoneJournalSurvivesRestartWithoutRenewingBenefitsOrMutatingDictionary() throws {
        let url = try PortableXCTestResources.app("dictionary", ext: "sqlite")
        func checksum() throws -> SHA256.Digest { SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe)) }
        let original = try checksum()
        let suite = "milestone-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let calendar = PracticeMilestones.calendar
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12)))
        let settings = SettingsStore(defaults: defaults)
        for offset in 0..<3 {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: start))
            settings.recordCompletedItem(id: 7, unaided: true, at: day, current: { true })
        }
        let weekly = try XCTUnwrap(settings.practiceMilestones)
        XCTAssertEqual(weekly.weekDays, 3)
        XCTAssertEqual(weekly.until, start.addingTimeInterval(3 * 86_400))
        let next = SettingsStore(defaults: defaults)
        let day = start.addingTimeInterval(2 * 86_400)
        next.recordCompletedItem(id: 7, unaided: true, at: day.addingTimeInterval(1), current: { true })
        XCTAssertEqual(next.practiceMilestones?.until, weekly.until)
        for id in 8...56 {
            next.recordCompletedItem(id: Int64(id), unaided: true, at: day.addingTimeInterval(Double(id)), current: { true })
        }
        let daily = try XCTUnwrap(next.practiceMilestones)
        XCTAssertEqual(daily.items.count, 50)
        XCTAssertEqual(daily.until, day.addingTimeInterval(86_456))
        let reopened = SettingsStore(defaults: defaults)
        reopened.recordCompletedItem(id: 56, unaided: false, at: day.addingTimeInterval(60), current: { true })
        XCTAssertEqual(reopened.practiceMilestones?.until, daily.until)
        XCTAssertFalse(daily.isGrantActive(nowEpochMs: Int64(daily.until.timeIntervalSince1970 * 1000)))
        XCTAssertEqual(try checksum(), original)
    }
}
