import AVFoundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class ZabonomuzV2ParityTests: XCTestCase {
    private func openRepository() throws -> DictionaryRepository {
        let url = try PortableXCTestResources.app("dictionary", ext: "sqlite")
        return try DictionaryRepository(databaseURL: url)
    }

    func testFsrsMatchesSharedGoldenVectorsAndSkillGating() throws {
        let url = try PortableXCTestResources.vector("fsrs_vectors", ext: "json")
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

    func testFsrsMatchesSharedReviewSequencesAndRetrievability() throws {
        struct Card: Decodable {
            let stability: Double
            let difficulty: Double
            let reps: Int
            let lapses: Int
        }
        struct Expected: Decodable {
            let stability: Double
            let difficulty: Double
            let reps: Int
            let lapses: Int
            let intervalDays: Int
        }
        struct ReviewCase: Decodable {
            let input: Card
            let rating: Int
            let elapsedDays: Double
            let expected: Expected
        }
        struct RetrievalCase: Decodable {
            let stability: Double
            let elapsedDays: Double
            let expected: Double
        }
        struct Vectors: Decodable {
            let version: String
            let sequenceCases: [ReviewCase]
            let retrievabilityCases: [RetrievalCase]
        }

        let url = try PortableXCTestResources.vector("fsrs_vectors", ext: "json")
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        XCTAssertEqual(vectors.version, FsrsScheduler.version)
        XCTAssertEqual(vectors.sequenceCases.count, 5)
        XCTAssertEqual(vectors.retrievabilityCases.count, 4)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for (index, row) in vectors.sequenceCases.enumerated() {
            let input = row.input
            let rating = try XCTUnwrap(FsrsRating(rawValue: row.rating))
            let current = FsrsState(stabilityDays: input.stability, difficulty: input.difficulty,
                                    reps: input.reps, lapses: input.lapses)
            let outcome = FsrsScheduler.review(current: current, rating: rating, elapsedDays: row.elapsedDays, now: now)
            let label = "FSRS sequence case \(index)"
            XCTAssertEqual(outcome.state.stabilityDays, row.expected.stability, accuracy: 1e-4, label)
            XCTAssertEqual(outcome.state.difficulty, row.expected.difficulty, accuracy: 1e-4, label)
            XCTAssertEqual(outcome.state.reps, row.expected.reps, label)
            XCTAssertEqual(outcome.state.lapses, row.expected.lapses, label)
            XCTAssertEqual(outcome.intervalDays, row.expected.intervalDays, label)
        }

        for (index, row) in vectors.retrievabilityCases.enumerated() {
            XCTAssertEqual(FsrsScheduler.retrievability(stabilityDays: row.stability, elapsedDays: row.elapsedDays),
                           row.expected, accuracy: 1e-4, "FSRS retrievability case \(index)")
        }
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
        XCTAssertEqual(BrandConfig.appDisplayName, "Jahon")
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
        XCTAssertEqual(DictionaryMode.allCases.map(\.compactTitle), ["TJ·RU", "TJ·EN", "UZ·RU", "UZ·EN", "RU·EN"])
        XCTAssertTrue(DictionaryMode.allCases.allSatisfy { !$0.flagPair.isEmpty && $0.base.flag != $0.partner.flag })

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
            trialEnd: Date.now.addingTimeInterval(604800),
            scheduleNotification: false
        )
        XCTAssertFalse(skippedRemoveAds)
        XCTAssertEqual(store.trialStartEpoch, 0)

        let trialDate = Date(timeIntervalSince1970: 1_700_000_000)
        let paid = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .yearly, settings: store, trialEnd: nil, now: trialDate, scheduleNotification: false
        )
        XCTAssertFalse(paid)
        XCTAssertEqual(store.trialStartEpoch, 0)
        let firstSub = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .yearly,
            settings: store,
            trialEnd: trialDate.addingTimeInterval(604800),
            now: trialDate,
            scheduleNotification: false
        )
        XCTAssertTrue(firstSub)
        XCTAssertEqual(store.trialStartEpoch, 1_700_000_000)

        let secondSub = await StoreKitManager.shared.recordSubscriptionAndScheduleTrialReminderIfNeeded(
            productId: .yearly,
            settings: store,
            trialEnd: trialDate.addingTimeInterval(604800),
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
    func testTwoDeviceBackupMergePreservesFsrsSkills() async throws {
        let suiteName = "tj.tajikdictionary.tests.syncmerge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        // Import a second, isolated learner alongside the default device profile.
        store.studyPlan = .pro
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

        try await store.importProfilesBackup(from: payloadA) { id, _, _, _ in id }
        try await store.importProfilesBackup(from: payloadB) { id, _, _, _ in id == 20 ? 120 : id }

        let exported = try store.exportAllProfilesData()
        let decoded = try FavoritesBackup.decodeProfiles(from: exported)
        let mergedEntry = try XCTUnwrap(decoded.profiles.first { $0.profile.id == profileId })
        XCTAssertEqual(mergedEntry.favorites.count, 1)
        XCTAssertEqual(mergedEntry.favorites.first?.entryId, 120)
        let mergedCard = try XCTUnwrap(mergedEntry.flashcards.first { $0.entryId == 10 })
        XCTAssertEqual(mergedCard.stabilityDays, 24.0, accuracy: 1e-6)
        XCTAssertEqual(mergedCard.productionReps, 2)
        XCTAssertEqual(mergedCard.contextReps, 1)
        XCTAssertEqual(mergedCard.listeningReps, 1)
        XCTAssertEqual(mergedCard.vocabState, VocabState.known.rawValue)
    }

    @MainActor
    func testIfThenScopedPreimageAndEditorGenerationPreserveExactTextAndRejectStaleClear() throws {
        typealias Preimage = SettingsStore.IfThenPlanPreimage
        typealias Record = SettingsStore.IfThenPlanRecord
        let profile = "fixture"
        let created: Int64 = 7
        let absent = try XCTUnwrap(Preimage.capture(rawObject: nil, profileID: profile, createdAtMs: created))
        let raw = "  After dinner "
        let data = try JSONEncoder().encode(Record(profileID: profile, createdAtMs: created, revision: UUID(), text: raw))
        let admitted = try XCTUnwrap(Preimage.capture(rawObject: data, profileID: profile, createdAtMs: created))
        XCTAssertEqual(admitted.text, raw)
        XCTAssertEqual(admitted.displayText, "After dinner")
        XCTAssertNil(Preimage.capture(rawObject: data, profileID: "other", createdAtMs: created))
        XCTAssertNil(Preimage.capture(rawObject: data, profileID: profile, createdAtMs: created + 1))
        XCTAssertNil(Preimage.capture(rawObject: "legacy malformed", profileID: profile, createdAtMs: created))
        XCTAssertFalse(Preimage.admits(String(repeating: "a", count: 121)))
        XCTAssertFalse(Preimage.admits("a" + String(repeating: "\u{0301}", count: 2049)))
        let clearedBytes = try JSONEncoder().encode(Record(profileID: profile, createdAtMs: created, revision: UUID(), text: ""))
        let cleared = try XCTUnwrap(Preimage.capture(rawObject: clearedBytes, profileID: profile, createdAtMs: created))
        XCTAssertNotEqual(absent, cleared)

        let settingsIdentity = NSObject(), contextIdentity = NSObject(), containerIdentity = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settingsIdentity), profileID: profile,
            createdAtMs: created, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(contextIdentity),
            containerID: ObjectIdentifier(containerIdentity))
        let origin = WordGameLaunchOrigin(owner: owner, practiceSessionID: UUID(), mode: .tjEn)
        let first = SettingsStore.IfThenPlanFrame(origin: origin, revision: UUID(), preimage: absent)
        let latest = SettingsStore.IfThenPlanFrame(origin: origin, revision: UUID(), preimage: admitted)
        let editor = UUID(), successor = UUID()
        XCTAssertTrue(IfThenEditorAdmission.permits(renderedID: editor, currentID: editor, clearing: false,
            renderedFrame: first, currentFrame: latest))
        XCTAssertFalse(IfThenEditorAdmission.permits(renderedID: editor, currentID: editor, clearing: true,
            renderedFrame: first, currentFrame: latest))
        XCTAssertTrue(IfThenEditorAdmission.permits(renderedID: editor, currentID: editor, clearing: true,
            renderedFrame: latest, currentFrame: latest))
        XCTAssertFalse(IfThenEditorAdmission.permits(renderedID: editor, currentID: successor, clearing: false,
            renderedFrame: latest, currentFrame: latest))
    }

    @MainActor
    func testIfThenUnregisteredOwnerCannotAdoptOrOverwriteLegacyGlobalPlan() throws {
        let suite = "if-then-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        defaults.set("unresolved original learner note", forKey: "if_then_plan_v2")
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let profile = settings.activeProfile
        let mounted = SavedWordProfileOrigin(profileID: profile.id, activation: settings.savedWordActivation,
                                              containerID: ObjectIdentifier(container))
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profile.id,
            createdAtMs: profile.createdAtMs, kind: profile.kind, activation: settings.savedWordActivation,
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let origin = WordGameLaunchOrigin(owner: owner, practiceSessionID: settings.practiceSessionID, mode: settings.studyMode)
        let frame = SettingsStore.IfThenPlanFrame(origin: origin, revision: settings.ifThenPlanRevision,
                                                  preimage: .init(raw: nil, text: ""))
        XCTAssertNil(settings.captureIfThenPlan(origin: origin, context: context, mountedOrigin: mounted))
        XCTAssertEqual(settings.writeIfThenPlan("new note", expected: frame, context: context, mountedOrigin: mounted), .unavailable)
        XCTAssertEqual(defaults.string(forKey: "if_then_plan_v2"), "unresolved original learner note")
        XCTAssertNil(defaults.object(forKey: SettingsStore.ifThenStorageKey(profileID: profile.id, createdAtMs: profile.createdAtMs)))
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
    }

    @MainActor
    func testDeletionTombstonesAndIfThenAndFocusWords() async throws {
        let suiteName = "tj.tajikdictionary.tests.tombstone.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        let rawPlan = "  After dinner, I will review 5 words  "
        defaults.set(rawPlan, forKey: "if_then_plan_v2")
        let activeProfile = store.activeProfile
        let scopedPlan = SettingsStore.IfThenPlanRecord(profileID: activeProfile.id, createdAtMs: activeProfile.createdAtMs,
                                                         revision: UUID(), text: rawPlan)
        let planData = try JSONEncoder().encode(scopedPlan)
        let plan = try XCTUnwrap(SettingsStore.IfThenPlanPreimage.capture(rawObject: planData,
            profileID: activeProfile.id, createdAtMs: activeProfile.createdAtMs))
        XCTAssertEqual(plan.text, rawPlan)
        XCTAssertEqual(plan.displayText, "After dinner, I will review 5 words")
        XCTAssertEqual(defaults.string(forKey: "if_then_plan_v2"), rawPlan)

        store.recordMistakeWord("китоб")
        store.recordMistakeWord("об")
        store.recordMistakeWord("мактаб")
        store.recordMistakeWord("китоб")
        store.recordMistakeWord("мактаб")
        store.recordMistakeWord("мактаб")
        XCTAssertEqual(store.recurringFocusWords, ["мактаб", "китоб"])
        store.clearRecurringMistakes()
        XCTAssertTrue(store.recurringFocusWords.isEmpty)

        // Import a second, isolated learner alongside the default device profile.
        store.studyPlan = .pro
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

        try await store.importProfilesBackup(from: payloadWithBoth) { id, _, _, _ in id }
        try await store.importProfilesBackup(from: payloadWithTombstone) { id, _, _, _ in id }

        let exported = try store.exportAllProfilesData()
        let decoded = try FavoritesBackup.decodeProfiles(from: exported)
        let merged = try XCTUnwrap(decoded.profiles.first { $0.profile.id == profileId })
        XCTAssertEqual(merged.favorites.map(\.entryId), [11])
        XCTAssertEqual(merged.deletedFavoriteIds, [42])
    }

    func testSixDimensionalFsrsAndConfidenceCalibration() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let guessedRes = FsrsScheduler.review(
            current: FsrsState(stabilityDays: 5.0, difficulty: 5.0, reps: 1, lapses: 0, vocabState: .learning),
            rating: .good,
            elapsedDays: 5.0,
            now: now,
            context: ReviewContext(skill: .production, confidence: .guessed, isFormPrompt: true)
        )
        XCTAssertTrue(guessedRes.calibratedGuess)
        XCTAssertEqual(guessedRes.state.calibratedGuesses, 1)
        XCTAssertEqual(guessedRes.state.formReps, 1)
        XCTAssertEqual(guessedRes.state.productionReps, 1)

        let overconfidentRes = FsrsScheduler.review(
            current: guessedRes.state,
            rating: .again,
            elapsedDays: 3.0,
            now: now,
            context: ReviewContext(skill: .context, confidence: .certain, isCollocation: true)
        )
        XCTAssertTrue(overconfidentRes.overconfidentError)
        XCTAssertEqual(overconfidentRes.state.overconfidentErrors, 1)
        XCTAssertEqual(overconfidentRes.intervalDays, 0)
        XCTAssertEqual(overconfidentRes.nextReviewAt.timeIntervalSince(now), 600, accuracy: 1.0)

        let contextRes = FsrsScheduler.review(
            current: FsrsState(stabilityDays: 10.0, difficulty: 4.0, reps: 2, lapses: 0, vocabState: .review),
            rating: .good,
            elapsedDays: 10.0,
            now: now,
            context: ReviewContext(skill: .context, isCollocation: true)
        )
        XCTAssertEqual(contextRes.state.contextReps, 1)
        XCTAssertEqual(contextRes.state.collocationReps, 1)
    }

    func testWritingAnalyzerAndSentenceExplainer() {
        let writing = WritingAnalyzer.analyze(
            text: "I goes to market yesterday to improve my confidence and practice",
            dueWords: ["confidence", "umbrella"],
            targetWords: ["practice"]
        )
        XCTAssertEqual(writing.usedDueWords, ["confidence"])
        XCTAssertEqual(writing.usedTargetWords, ["practice"])
        XCTAssertTrue(writing.issues.contains { $0.id == "sv_i_goes" && $0.grammarTopicId == "A1-U01-T01" })
        XCTAssertTrue(writing.issues.contains { $0.id == "missing_article_place" && $0.grammarTopicId == "A1-U03-T01" })
        XCTAssertGreaterThanOrEqual(writing.scoreOutOfTen, 1.0)
        XCTAssertLessThanOrEqual(writing.scoreOutOfTen, 10.0)

        let explained = SentenceExplainerAnalyzer.analyze(sentence: "If she is working tomorrow I will help her")
        XCTAssertGreaterThanOrEqual(explained.tokens.count, 8)
        XCTAssertTrue(explained.patterns.contains { $0.id == "conditional" && $0.grammarTopicId == "B1-U03-T01" })
        XCTAssertTrue(explained.patterns.contains { $0.id == "continuous" && $0.grammarTopicId == "A1-U05-T01" })
    }

    func testRecurringErrorRemediationDetection() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let recentEvents = (0..<4).map { idx in
            ZeroWillpowerEngine.ErrorEventSnapshot(
                category: "writing:A1-U03-T01",
                source: "writing_studio",
                itemId: "p_\(idx)",
                createdAt: now.addingTimeInterval(-Double(idx) * 3600)
            )
        }
        let staleEvent = ZeroWillpowerEngine.ErrorEventSnapshot(
            category: "vocab:en",
            source: "word_game",
            itemId: "99",
            createdAt: now.addingTimeInterval(-30 * 86_400)
        )
        let remediations = ZeroWillpowerEngine.detectRecurringErrorPatterns(events: recentEvents + [staleEvent], threshold: 4, windowDays: 14, now: now)
        XCTAssertEqual(remediations.count, 1)
        XCTAssertEqual(remediations.first?.grammarTopicId, "A1-U03-T01")
        XCTAssertEqual(remediations.first?.count, 4)
    }

    func testMediaCatalogSeedParsing() throws {
        let url = try PortableXCTestResources.app("media_catalog_seed", ext: "json")
        let repo = MediaCatalogRepository(bundleURL: url)
        let catalog = try XCTUnwrap(repo.loadCatalog())
        XCTAssertEqual(catalog.series.count, 3)
        XCTAssertGreaterThanOrEqual(catalog.lessons.count, 12)
        let firstLesson = try XCTUnwrap(repo.lesson(id: catalog.lessons[0].id))
        XCTAssertFalse(firstLesson.cues.isEmpty)
        XCTAssertFalse(firstLesson.questions.isEmpty)

        let acceptedByID = [
            "q_tr02_3": ["hotel"],
            "q_wk02_3": ["practice", "practise"],
            "q_lf01_3": ["menu"],
            "q_lf03_3": ["days"],
            "q_ap02_2": ["4", "four"],
        ]
        let gapQuestions = catalog.lessons.flatMap(\.questions).filter { $0.questionType == "gap_fill" }
        XCTAssertEqual(gapQuestions.count, acceptedByID.count)
        XCTAssertEqual(Set(gapQuestions.map(\.id)), Set(acceptedByID.keys))
        for question in gapQuestions {
            let accepted = try XCTUnwrap(acceptedByID[question.id])
            XCTAssertEqual(question.answer, .choices(accepted))
            for answer in accepted {
                XCTAssertTrue(question.answer.matches(answer), question.id)
            }
            XCTAssertFalse(question.answer.matches(""), question.id)
            XCTAssertFalse(question.answer.matches("not an accepted answer"), question.id)
        }
    }

    func testMediaGapFillRejectsMalformedBlankAlternatives() throws {
        let question: [String: Any] = [
            "id": "fixture", "sequence_no": 1, "skill_focus": "detail",
            "question_type": "gap_fill", "segment_start_ms": 0, "segment_end_ms": 1000,
            "prompt": "A ___",
        ]

        func decode(_ additions: [String: Any]) throws -> MediaQuestion {
            let payload = question.merging(additions) { _, replacement in replacement }
            return try JSONDecoder().decode(MediaQuestion.self, from: JSONSerialization.data(withJSONObject: payload))
        }

        XCTAssertThrowsError(try decode([:]))
        XCTAssertThrowsError(try decode(["blanks": [[""]]]))
        XCTAssertThrowsError(try decode(["blanks": [[]]]))
        XCTAssertThrowsError(try decode(["blanks": [["hotel"], ["station"]]]))
        XCTAssertThrowsError(try decode(["prompt": "A ___ and ___", "blanks": [["hotel"]]]))
        XCTAssertThrowsError(try decode(["question_type": "mcq", "blanks": [["hotel"]]]))
        XCTAssertEqual(try decode(["question_type": "true_false", "answer": false]).answer, .bool(false))
    }

    func testFirebaseRemoteConfigParsingAndLegacySupabaseRetirement() async {
        let json = """
        {
          "brand": "Jahon",
          "duelsBackend": "firebase",
          "duelLeaguesEnabled": false,
          "interstitialsEnabled": true,
          "maxInterstitialsPerDay": 4
        }
        """
        let parsed = SupabaseSyncClient.parseFirebaseRemoteConfig(Data(json.utf8))
        XCTAssertEqual(parsed?.duelsBackend, "firebase")
        XCTAssertEqual(parsed?.duelLeaguesEnabled, false)
        XCTAssertEqual(parsed?.interstitialsEnabled, true)
        XCTAssertEqual(parsed?.interstitialMaxPerDay, 4)

        XCTAssertFalse(SupabaseSyncClient.legacySupabaseEnabled)
        let matchesResult = await SupabaseSyncClient.shared.duelFetchActiveMatchesResult(
            installId: "test-install",
            secretToken: "test-secret"
        )
        XCTAssertNil(matchesResult)
        let optOutOk = await SupabaseSyncClient.shared.duelSetLeagueOptOut(
            installId: "test-install",
            secretToken: "test-secret",
            language: "en",
            optOut: true
        )
        XCTAssertFalse(optOutOk)
        let mm = await SupabaseSyncClient.shared.duelMatchmake(
            installId: "test-install",
            secretToken: "test-secret",
            action: "enqueue"
        )
        XCTAssertEqual(mm.status, "error")
        XCTAssertEqual(mm.error, "OFFLINE")

        // Extended Firebase feature flags and offline championship/call short-circuits
        let extJSON = """
        {
          "brand": "Jahon",
          "duelsBackend": "firebase",
          "duelLeaguesEnabled": false,
          "championshipEnabled": true,
          "referralsEnabled": true,
          "cloudSyncEnabled": true,
          "studyBuddyEnabled": false,
          "functionsBaseUrl": "https://europe-west1-zabonomuz.cloudfunctions.net",
          "rtdbUrl": "https://zabonomuz-default-rtdb.europe-west1.firebasedatabase.app"
        }
        """
        let extParsed = SupabaseSyncClient.parseFirebaseRemoteConfig(Data(extJSON.utf8))
        XCTAssertEqual(extParsed?.championshipEnabled, true)
        XCTAssertEqual(extParsed?.referralsEnabled, false)
        XCTAssertEqual(extParsed?.cloudSyncEnabled, true)
        XCTAssertEqual(extParsed?.studyBuddyEnabled, false)
        XCTAssertEqual(extParsed?.functionsBaseUrl, "https://europe-west1-zabonomuz.cloudfunctions.net")
        XCTAssertEqual(extParsed?.rtdbUrl, "https://zabonomuz-default-rtdb.europe-west1.firebasedatabase.app")

        let enrolled = await SupabaseSyncClient.shared.duelChampionshipEnroll(
            installId: "test-install",
            secretToken: "test-secret",
            weekKey: "2026-W52",
            alias: "Arman"
        )
        XCTAssertFalse(enrolled)
        let withdrawn = await SupabaseSyncClient.shared.duelChampionshipWithdraw(
            installId: "test-install",
            secretToken: "test-secret",
            weekKey: "2026-W52"
        )
        XCTAssertFalse(withdrawn)
        let champStatus = await SupabaseSyncClient.shared.duelChampionshipStatus(
            installId: "test-install",
            weekKey: "2026-W52"
        )
        XCTAssertNil(champStatus)
        let called = await SupabaseSyncClient.shared.duelCallForChallenge(
            installId: "test-install",
            secretToken: "test-secret",
            targetUid: "target-uid"
        )
        XCTAssertFalse(called)

        // Compact Firebase RTDB header + ID-only /last move parsing (§30.18.2, zero raw word text)
        let compactHeader: [String: Any] = [
            "l": "en",
            "f": "classic",
            "tp": "per_turn_45s",
            "p1": "uid-1",
            "p2": "uid-2",
            "st": "active",
            "turn": "uid-2",
            "seq": 3,
            "req": "t",
            "minL": 2,
            "dl": 1_766_172_050_000,
            "l1": 3,
            "l2": 3,
            "rx1": "nice_word",
        ]
        let parsedMatch = SupabaseSyncClient.parseMatchDict(compactHeader, fallbackId: "match-abc")
        XCTAssertNotNil(parsedMatch)
        XCTAssertEqual(parsedMatch?.id, "match-abc")
        XCTAssertEqual(parsedMatch?.timerPolicy, "per_turn_45s")
        XCTAssertEqual(parsedMatch?.player1Id, "uid-1")
        XCTAssertEqual(parsedMatch?.currentTurnPlayer, "uid-2")
        XCTAssertEqual(parsedMatch?.requiredLetter, "t")
        XCTAssertEqual(parsedMatch?.turnSeq, 3)

        if let parsedMatch {
            let compactLast: [String: Any] = [
                "f": "en:w:51397",
                "i": 51397,
                "n": "t",
                "p": 1,
                "s": 3,
                "op": "op-3",
                "ts": 1_766_172_005_000,
            ]
            let parsedMove = SupabaseSyncClient.parseCompactLastMove(match: parsedMatch, last: compactLast)
            XCTAssertNotNil(parsedMove)
            XCTAssertEqual(parsedMove?.turnSeq, 3)
            XCTAssertEqual(parsedMove?.playerId, "uid-1")
            XCTAssertEqual(parsedMove?.lemmaEntryId, 51397)
            XCTAssertEqual(parsedMove?.nextLetter, "t")
        }

        // Bundled GoogleService-Info.plist validation (zabonomuz, europe-west1 RTDB, zero analytics/ads flags)
        let fbCfg = FirebaseProjectConfig.bundled
        XCTAssertNotNil(fbCfg)
        XCTAssertEqual(fbCfg?.projectId, "zabonomuz")
        XCTAssertEqual(fbCfg?.bundleId, "tj.tajikdictionary")
        XCTAssertEqual(fbCfg?.gcmSenderId, "422201806143")
        XCTAssertEqual(fbCfg?.databaseUrl, "https://zabonomuz-default-rtdb.europe-west1.firebasedatabase.app")
        XCTAssertEqual(fbCfg?.isAnalyticsEnabled, false)
        XCTAssertEqual(fbCfg?.isAdsEnabled, false)
    }

    func testAudioSessionRouteStateTracksCategoryTransitions() {
        var state = AudioSessionRouteState()
        XCTAssertTrue(state.needsCategoryUpdate(category: .playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers]))

        state.markApplied(category: .playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers], active: true)
        XCTAssertFalse(state.needsCategoryUpdate(category: .playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers]))

        // Switching to .record (Voice Search) must require re-applying .playback afterward.
        XCTAssertTrue(state.needsCategoryUpdate(category: .record, mode: .measurement, options: [.duckOthers]))
        state.markApplied(category: .record, mode: .measurement, options: [.duckOthers], active: true)
        XCTAssertTrue(state.needsCategoryUpdate(category: .playback, mode: .spokenAudio, options: [.mixWithOthers, .duckOthers]))

        state.markInactive()
        XCTAssertFalse(state.isActive)
    }

    @MainActor
    func testSpeechSpeakerUzbekCapabilityConsistency() {
        let hasVoice = AVSpeechSynthesisVoice(language: "uz-UZ") != nil || AVSpeechSynthesisVoice(language: "tr-TR") != nil
        XCTAssertEqual(SpeechSpeaker.shared.canSpeak(.uzbek), hasVoice)
    }
}
