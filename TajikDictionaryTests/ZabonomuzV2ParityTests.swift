import XCTest
@testable import TajikDictionary

final class ZabonomuzV2ParityTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func openRepository() throws -> DictionaryRepository {
        let url = Bundle.main.url(forResource: "dictionary", withExtension: "sqlite")
            ?? Self.repoRootURL.appendingPathComponent("shared/dist/dictionary.sqlite")
        return try DictionaryRepository(databaseURL: url)
    }

    func testFsrsMatchesSharedGoldenVectorsAndSkillGating() throws {
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/fsrs_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let initCases = try XCTUnwrap(root["initialCases"] as? [[String: Any]])
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for item in initCases {
            let grade = try XCTUnwrap(item["rating"] as? Int)
            let rating = try XCTUnwrap(FsrsRating(rawValue: grade))
            let exp = try XCTUnwrap(item["expected"] as? [String: Any])
            let res = FsrsScheduler.review(current: FsrsState(), rating: rating, elapsedDays: 0, now: now)
            XCTAssertEqual(res.state.stabilityDays, (exp["stability"] as? NSNumber)?.doubleValue ?? 0, accuracy: 1e-4)
            XCTAssertEqual(res.state.difficulty, (exp["difficulty"] as? NSNumber)?.doubleValue ?? 0, accuracy: 1e-4)
            XCTAssertEqual(res.state.reps, exp["reps"] as? Int)
            XCTAssertEqual(res.state.lapses, exp["lapses"] as? Int)
            XCTAssertEqual(res.intervalDays, exp["intervalDays"] as? Int)
        }

        // Recognition alone does not graduate a card to KNOWN
        let highStab = FsrsState(stabilityDays: 25.0, difficulty: 2.0, reps: 2, lapses: 0, vocabState: .review)
        let recogOnly = FsrsScheduler.review(current: highStab, rating: .good, elapsedDays: 20, now: now, skill: .recognition)
        XCTAssertNotEqual(recogOnly.state.vocabState, .known)

        let produced = FsrsScheduler.review(current: recogOnly.state, rating: .good, elapsedDays: 20, now: now, skill: .production)
        XCTAssertEqual(produced.state.vocabState, .known)
    }

    func testUzbekTransliterator() {
        XCTAssertEqual(UzbekTransliterator.toCyrillic("o'zbekiston"), "ўзбекистон")
        XCTAssertEqual(UzbekTransliterator.toCyrillic("erkin"), "эркин")
        XCTAssertEqual(UzbekTransliterator.toCyrillic("gʻalla"), "ғалла")
        XCTAssertEqual(UzbekTransliterator.toLatin("ўзбек"), "o\u{02BB}zbek")
        XCTAssertEqual(UzbekTransliterator.toLatin("ғалаба"), "g\u{02BB}alaba")
        XCTAssertTrue(UzbekTransliterator.looksLatin("Oʻzbekiston"))
        XCTAssertTrue(UzbekTransliterator.looksCyrillic("ўзбек"))
    }

    func testZeroWillpowerEngineAndAdPacing() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cal = Calendar(identifier: .gregorian)
        let d1 = cal.date(byAdding: .day, value: -4, to: now)!
        let fmt = DateFormatter()
        fmt.calendar = cal
        fmt.dateFormat = "yyyy-MM-dd"

        let cards = [
            WordProgressSnapshot(entryId: 1, masteryStage: 2, stabilityDays: 10, repetitions: 2, lastReviewedAt: d1, nextReviewAt: now.addingTimeInterval(-60))
        ]
        let logs = [DailyStudySnapshot(dateKey: fmt.string(from: d1), wordsReviewed: 5, wordsLearned: 1, xpEarned: 20, roundsCompleted: 1)]
        let plan = ZeroWillpowerEngine.buildComebackPlan(cards: cards, logs: logs, now: now)
        XCTAssertNotNil(plan)
        XCTAssertEqual(plan?.daysAway, 4)

        let rounds = AdConfig.roundsBetweenInterstitials
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, daysSinceInstall: 2, lifetimeRounds: 10))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, daysSinceInstall: 5, lifetimeRounds: 4))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, interstitialsShownToday: AdConfig.maxInterstitialsPerDay))
        XCTAssertFalse(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000, adsSuppressed: true))
        XCTAssertTrue(InterstitialPacing.isDue(roundsSinceLast: rounds, lastShownAt: nil, now: 1000))
    }

    func testBrandConfigAndDeepLinkSchemes() {
        XCTAssertEqual(BrandConfig.appDisplayName, "Zabonomuz")
        XCTAssertEqual(BrandConfig.deepLinkScheme, "zabonomuz")
        XCTAssertEqual(BrandConfig.legacyScheme, "tajikdictionary")
        XCTAssertEqual(BrandConfig.appShareURL, "https://zabonomuz.app")
        XCTAssertEqual(SpotlightIndexer.entryId(from: URL(string: "zabonomuz://entry/42")!), 42)
        XCTAssertEqual(SpotlightIndexer.entryId(from: URL(string: "tajikdictionary://entry/42")!), 42)
    }

    func testMultiPairCurriculumAndUzbekRepository() async throws {
        let repo = try openRepository()

        let ruEn = try await repo.learningCandidates(topic: nil, mode: .ruEn, limit: 250)
        XCTAssertEqual(ruEn.count, 250)
        XCTAssertTrue(ruEn.allSatisfy { $0.language == .russian && !$0.preview.isEmpty })

        let uzEn = try await repo.learningCandidates(topic: nil, mode: .uzEn, limit: 150)
        XCTAssertEqual(uzEn.count, 150)
        XCTAssertTrue(uzEn.allSatisfy { $0.language == .uzbek && !$0.preview.isEmpty })

        let uzRu = try await repo.learningCandidates(topic: nil, mode: .uzRu, limit: 150)
        XCTAssertEqual(uzRu.count, 150)
        XCTAssertTrue(uzRu.allSatisfy { $0.language == .uzbek && !$0.preview.isEmpty })

        let tjEn = try await repo.learningCandidates(topic: nil, mode: .tjEn, limit: 100)
        XCTAssertEqual(tjEn.count, 100)
        XCTAssertTrue(tjEn.allSatisfy { $0.language == .tajik && !$0.preview.isEmpty })

        XCTAssertEqual(DictionaryMode.allCases, [.tjRu, .tjEn, .uzRu, .uzEn, .ruEn])
        XCTAssertNil(DictionaryMode(rawValue: "tjUz"))

        let uzSearch = try await repo.search(query: "salom", mode: .uzEn)
        XCTAssertFalse(uzSearch.results.isEmpty)
        XCTAssertTrue(uzSearch.results.contains { $0.language == .uzbek })
    }

    func testIpaAndExamPacksInBundledDatabase() async throws {
        let repo = try openRepository()

        let ielts = try await repo.examPackCandidates(examTag: "ielts", mode: .tjEn, limit: 120)
        XCTAssertGreaterThanOrEqual(ielts.count, 50)

        let toefl = try await repo.examPackCandidates(examTag: "toefl", mode: .tjEn, limit: 120)
        XCTAssertGreaterThanOrEqual(toefl.count, 50)

        let torfl = try await repo.examPackCandidates(examTag: "torfl_patent", mode: .tjRu, limit: 120)
        XCTAssertGreaterThanOrEqual(torfl.count, 50)

        let hello = try await repo.entry(id: 19)
        XCTAssertEqual(hello?.ipa, "/həˈloʊ/")

        let adult = try await repo.entry(id: 148)
        XCTAssertEqual(adult?.examTag, "ielts")
    }

    @MainActor
    func testTrialReminderAndStudyBuddyHelpers() async {
        XCTAssertEqual(AmbientNotificationManager.trialReminderDelaySeconds(), 5 * 86_400)
        XCTAssertTrue(PlusProductId.monthly.isSubscription)
        XCTAssertTrue(PlusProductId.yearly.isSubscription)
        XCTAssertTrue(PlusProductId.family.isSubscription)
        XCTAssertFalse(PlusProductId.removeAds.isSubscription)

        let suiteName = "tj.tajikdictionary.tests.v2parity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        let skippedRemoveAds = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .removeAds,
            settings: store,
            scheduleNotification: false
        )
        XCTAssertFalse(skippedRemoveAds)
        XCTAssertEqual(store.trialStartEpoch, 0)

        let trialDate = Date(timeIntervalSince1970: 1_700_000_000)
        let firstSub = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .yearly,
            settings: store,
            now: trialDate,
            scheduleNotification: false
        )
        XCTAssertTrue(firstSub)
        XCTAssertEqual(store.trialStartEpoch, 1_700_000_000)

        let secondSub = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .yearly,
            settings: store,
            now: trialDate.addingTimeInterval(3600),
            scheduleNotification: false
        )
        XCTAssertFalse(secondSub)
        XCTAssertEqual(store.trialStartEpoch, 1_700_000_000)

        XCTAssertEqual(SettingsStore.buddyCode(for: "abcdef12-3456-7890"), "BD-ABCDEF")
    }

    func testGameRatingNoSpeedInflationAndMistakeDiagnosis() {
        XCTAssertEqual(
            FsrsScheduler.ratingForGameOutcome(isCorrect: true, usedHintOrNearMiss: false, wasRetriedInRound: false),
            .good
        )
        XCTAssertEqual(
            FsrsScheduler.ratingForGameOutcome(isCorrect: true, usedHintOrNearMiss: true, wasRetriedInRound: false),
            .hard
        )
        XCTAssertEqual(
            FsrsScheduler.ratingForGameOutcome(isCorrect: false, usedHintOrNearMiss: false, wasRetriedInRound: false),
            .again
        )
        XCTAssertEqual(
            FsrsScheduler.ratingForGameOutcome(
                isCorrect: true,
                usedHintOrNearMiss: false,
                wasRetriedInRound: false,
                explicitOverride: .hard
            ),
            .hard
        )

        let spelling = WordGameEngine.diagnoseMistake(
            attempt: "hause",
            target: "house",
            headword: "хона",
            preview: "house, home"
        )
        XCTAssertTrue(spelling.contains("Close spelling"))

        let form = WordGameEngine.diagnoseMistake(
            attempt: "go",
            target: "to go",
            headword: "рафтан",
            preview: "to go"
        )
        XCTAssertTrue(form.contains("Form check"))

        let contrast = WordGameEngine.diagnoseMistake(
            attempt: "book",
            target: "water",
            headword: "об",
            preview: "water"
        )
        XCTAssertTrue(contrast.contains("You answered \"book\""))
    }

    @MainActor
    func testTwoDeviceBackupMergePreservesFsrsSkills() throws {
        let suiteName = "tj.tajikdictionary.tests.syncmerge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        let profileId = "p_sync_\(UUID().uuidString.prefix(8))"
        let profile = LearnerProfile(id: profileId, name: "SyncTester", avatar: "🦊", colorHex: "#087653", kind: .adult, createdAtMs: 1_700_000_000_000)
        defer { _ = store.deleteProfile(id: profileId) }

        let devACard = FavoritesBackup.FlashcardRecord(
            entryId: 10,
            lang: "tg",
            headword: "китоб",
            preview: "book",
            repetitions: 3,
            intervalDays: 10,
            easeFactor: 2.5,
            nextReviewAt: 1_700_864_000_000,
            masteryStage: 2,
            stabilityDays: 10.0,
            lapses: 0,
            lastReviewedAt: 1_700_000_000_000,
            isKnownSkipped: false,
            difficulty: 4.2,
            vocabState: "REVIEW",
            recognitionReps: 2,
            productionReps: 2,
            contextReps: 0,
            listeningReps: 1
        )
        let devBCard = FavoritesBackup.FlashcardRecord(
            entryId: 10,
            lang: "tg",
            headword: "китоб",
            preview: "book",
            repetitions: 4,
            intervalDays: 24,
            easeFactor: 2.5,
            nextReviewAt: 1_702_000_000_000,
            masteryStage: 3,
            stabilityDays: 24.0,
            lapses: 1,
            lastReviewedAt: 1_700_500_000_000,
            isKnownSkipped: false,
            difficulty: 3.9,
            vocabState: "REVIEW",
            recognitionReps: 1,
            productionReps: 0,
            contextReps: 1,
            listeningReps: 0
        )

        let payloadA = try FavoritesBackup.encodeProfiles(
            profiles: [
                FavoritesBackup.ProfileEntryBackup(
                    profile: profile,
                    settings: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue),
                    favorites: [],
                    flashcards: [devACard],
                    dailyLogs: []
                )
            ],
            activeProfileId: profileId
        )
        let payloadB = try FavoritesBackup.encodeProfiles(
            profiles: [
                FavoritesBackup.ProfileEntryBackup(
                    profile: profile,
                    settings: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue),
                    favorites: [FavoritesBackup.Record(entryId: 20, lang: "tg", headword: "об", preview: "water", addedAt: 1_700_500_000_000)],
                    flashcards: [devBCard],
                    dailyLogs: []
                )
            ],
            activeProfileId: profileId
        )

        try store.importProfilesBackup(from: payloadA)
        try store.importProfilesBackup(from: payloadB)

        let exported = try store.exportAllProfilesData()
        let decoded = try FavoritesBackup.decodeProfiles(from: exported)
        let mergedEntry = try XCTUnwrap(decoded.profiles.first { $0.profile.id == profileId })
        XCTAssertEqual(mergedEntry.favorites.count, 1)
        let mergedCard = try XCTUnwrap(mergedEntry.flashcards.first { $0.entryId == 10 })
        XCTAssertEqual(mergedCard.stabilityDays, 24.0, accuracy: 1e-6)
        XCTAssertEqual(mergedCard.productionReps, 2)
        XCTAssertEqual(mergedCard.contextReps, 1)
        XCTAssertEqual(mergedCard.listeningReps, 1)
        XCTAssertEqual(mergedCard.vocabState, VocabState.known.rawValue)
    }

    @MainActor
    func testDeletionTombstonesAndIfThenAndFocusWords() throws {
        let suiteName = "tj.tajikdictionary.tests.tombstone.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        store.ifThenPlan = "  After dinner, I will review 5 words  "
        XCTAssertEqual(store.ifThenPlan, "After dinner, I will review 5 words")

        store.recordMistakeWord("китоб")
        store.recordMistakeWord("об")
        store.recordMistakeWord("мактаб")
        store.recordMistakeWord("китоб")
        store.recordMistakeWord("мактаб")
        store.recordMistakeWord("мактаб")
        XCTAssertEqual(store.recurringFocusWords, ["мактаб", "китоб"])
        store.clearRecurringMistakes()
        XCTAssertTrue(store.recurringFocusWords.isEmpty)

        let profileId = "p_tomb_\(UUID().uuidString.prefix(8))"
        let profile = LearnerProfile(id: profileId, name: "TombTester", avatar: "🦊", colorHex: "#087653", kind: .adult, createdAtMs: 1_700_000_000_000)
        defer { _ = store.deleteProfile(id: profileId) }

        let fav1 = FavoritesBackup.Record(entryId: 11, lang: "tg", headword: "китоб", preview: "book", addedAt: 1_700_000_000_000)
        let fav2 = FavoritesBackup.Record(entryId: 42, lang: "tg", headword: "об", preview: "water", addedAt: 1_700_000_000_000)
        let payloadWithBoth = try FavoritesBackup.encodeProfiles(
            profiles: [
                FavoritesBackup.ProfileEntryBackup(
                    profile: profile,
                    settings: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue),
                    favorites: [fav1, fav2],
                    flashcards: [],
                    dailyLogs: []
                )
            ],
            activeProfileId: profileId
        )
        let payloadWithTombstone = try FavoritesBackup.encodeProfiles(
            profiles: [
                FavoritesBackup.ProfileEntryBackup(
                    profile: profile,
                    settings: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue),
                    favorites: [fav1],
                    flashcards: [],
                    dailyLogs: [],
                    deletedFavoriteIds: [42]
                )
            ],
            activeProfileId: profileId
        )

        try store.importProfilesBackup(from: payloadWithBoth)
        try store.importProfilesBackup(from: payloadWithTombstone)

        let exported = try store.exportAllProfilesData()
        let decoded = try FavoritesBackup.decodeProfiles(from: exported)
        let merged = try XCTUnwrap(decoded.profiles.first { $0.profile.id == profileId })
        XCTAssertEqual(merged.favorites.map(\.entryId), [11])
        XCTAssertEqual(merged.deletedFavoriteIds, [42])
    }
}
