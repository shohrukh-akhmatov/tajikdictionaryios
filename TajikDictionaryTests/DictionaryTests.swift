import CoreSpotlight
import XCTest
import SwiftData
@testable import TajikDictionary

final class DictionaryTests: XCTestCase {
    #if DEBUG
    @MainActor
    func testPrivateSavedPracticeRejectsStudyModeABAWithoutRejectingSameValue() async throws {
        typealias Deck = WitnessedSavedWordGameDeck
        let suite = "test.saved-study-mode-generation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let initial = DictionaryMode.tjEn
        let other = DictionaryMode.tjRu
        settings.mode = .tjEn
        settings.studyMode = initial

        let container = try ModelContainer(
            for: FavoriteItem.self, FlashcardProgress.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let profile = settings.activeProfile
        let origin = SavedWordProfileOrigin(profileID: profile.id,
            activation: settings.savedWordActivation, containerID: ObjectIdentifier(container))
        let viewGeneration = UUID()
        let sha = String(repeating: "a", count: 64)
        let saved = FavoriteItem(entryId: 41, lang: "en", headword: "water", preview: "об")
        saved.savedPracticeSourceReceipt = "dictionary-entry:v1:\(sha):41"
        context.insert(saved)
        try context.save()

        let card = WordCardCandidate(entryId: 161, language: .tajik, headword: "об", preview: "water",
            pos: .noun, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        let row = Deck.Row(sourceEntryID: 41, card: card, canonicalTargetReceipt: "dictionary-review:v1:\(sha):161")

        func deck(duringMap: () -> Void) async -> [Deck.Row]? {
            await Deck.resolveOriginal(origin: origin, contextID: ObjectIdentifier(context),
                settings: settings, context: context, mode: initial, isOriginalSavedRound: { true }) { _ in
                duringMap()
                return [row]
            }
        }
        let generation = settings.savedPracticeStudyModeGeneration
        let same = await deck {
            settings.studyMode = initial
            settings.mode = .tjRu
        }
        XCTAssertEqual(same?.map(\.sourceEntryID), [41])
        XCTAssertEqual(settings.savedPracticeStudyModeGeneration, generation)

        let reloadedABA = await deck {
            // This setter still runs during reload even when default writes are suppressed.
            _ = settings.upsertImportedProfile(profile, settingsBackup: .init(studyMode: other.rawValue))
            XCTAssertEqual(settings.studyMode, other)
            XCTAssertNotEqual(settings.savedPracticeStudyModeGeneration, generation)
            _ = settings.upsertImportedProfile(profile, settingsBackup: .init(studyMode: initial.rawValue))
        }
        XCTAssertNil(reloadedABA)
        XCTAssertEqual(settings.studyMode, initial)
        XCTAssertEqual(settings.savedWordActivation, origin.activation)

        func inspect(_ mode: DictionaryMode) async -> Deck.ClassicOffer? {
            let scope = Deck.ClassicScope(origin: origin, context: context, settings: settings,
                mode: mode, viewGeneration: viewGeneration)
            return await Deck.inspectClassicOfferOriginal(
                sourceID: 41, targetID: 161, scope: scope, settings: settings, context: context,
                isOriginalClassicView: { $0 == viewGeneration }
            ) { _ in [row] }
        }
        let oldOffer = await inspect(initial)
        let staleGrade = await Deck.commitClassicRatingOriginal(
            try XCTUnwrap(oldOffer), rating: .good, now: Date(timeIntervalSince1970: 1_700_000_000),
            settings: settings, context: context, isOriginalClassicView: { $0 == viewGeneration }
        ) { _ in
            settings.studyMode = other
            settings.studyMode = initial
            return [row]
        }
        XCTAssertFalse(staleGrade)
        XCTAssertEqual(settings.studyMode, initial)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FlashcardProgress>()), 0)
        XCTAssertEqual(saved.savedPracticeSourceReceipt, "dictionary-entry:v1:\(sha):41")
        XCTAssertFalse(context.hasChanges)
        settings.studyMode = other
        let fresh = await inspect(other)
        XCTAssertNotNil(fresh)
    }
    #endif

    #if DEBUG
    @MainActor
    func testPrivateClassicGradeRejectsReplayAndUnprovedCollision() async throws {
        typealias Deck = WitnessedSavedWordGameDeck
        let suite = "test.witnessed-classic.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let container = try ModelContainer(for: FavoriteItem.self, FlashcardProgress.self,
            DailyStudyLog.self, CoinTransactionRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let generation = UUID()
        let origin = SavedWordProfileOrigin(profileID: settings.activeProfile.id,
            activation: settings.savedWordActivation, containerID: ObjectIdentifier(container))
        let scope = Deck.ClassicScope(origin: origin, context: context, settings: settings,
            mode: settings.studyMode, viewGeneration: generation)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let sha = String(repeating: "a", count: 64)
        let saved = FavoriteItem(entryId: 41, lang: "en", headword: "water", preview: "об")
        saved.savedPracticeSourceReceipt = "dictionary-entry:v1:\(sha):41"
        context.insert(saved)
        let old = FlashcardProgress(entryId: 161, lang: "tg", headword: "old", preview: "stored", repetitions: 7)
        context.insert(old)
        try context.save()
        let card = WordCardCandidate(entryId: 161, language: .tajik, headword: "об", preview: "water",
            pos: .noun, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        let row = Deck.Row(sourceEntryID: 41, card: card, canonicalTargetReceipt: "dictionary-review:v1:\(sha):161")
        func inspect() async -> Deck.ClassicOffer? {
            await Deck.inspectClassicOfferOriginal(sourceID: 41, targetID: 161, scope: scope, settings: settings,
                context: context, isOriginalClassicView: { $0 == generation }) { _ in [row] }
        }
        func commit(_ offer: Deck.ClassicOffer, date: Date, change: (() throws -> Void)? = nil) async -> Bool {
            await Deck.commitClassicRatingOriginal(offer, rating: .good, now: date, settings: settings, context: context,
                isOriginalClassicView: { $0 == generation }) { _ in
                do { try change?() } catch { XCTFail("Synthetic mutation failed: \(error)"); return nil }
                return [row]
            }
        }
        let collision = await inspect()
        XCTAssertNil(collision)
        XCTAssertEqual(old.preview, "stored")
        XCTAssertEqual(old.repetitions, 7)
        context.delete(old) // Test fixture only: make a truly unoccupied target for the positive case.
        try context.save()
        let first = await inspect()
        let offer = try XCTUnwrap(first)
        let noRepository = await Deck.commitClassicRating(offer, rating: .good, now: now,
            settings: settings, context: context, isOriginalClassicView: { $0 == generation })
        XCTAssertFalse(noRepository)
        let fresh = await commit(offer, date: now)
        XCTAssertTrue(fresh)
        let replay = await commit(offer, date: now.addingTimeInterval(1))
        XCTAssertFalse(replay)

        let progress = try XCTUnwrap(context.fetch(FetchDescriptor<FlashcardProgress>()).first)
        let id = progress.persistentModelID
        XCTAssertEqual(progress.savedPracticeTargetReceipt, row.canonicalTargetReceipt)
        XCTAssertEqual(progress.lastReviewedAt, now)
        let prior = await inspect()
        let expected = try XCTUnwrap(prior)
        let changed = await commit(expected, date: now.addingTimeInterval(60)) {
            progress.formReps += 1
            try context.save()
        }
        XCTAssertFalse(changed)
        XCTAssertEqual(progress.lastReviewedAt, now)
        let ready = await inspect()
        let resumed = await commit(try XCTUnwrap(ready), date: now.addingTimeInterval(86_400))
        XCTAssertTrue(resumed)
        XCTAssertEqual(progress.persistentModelID, id)
        XCTAssertEqual(progress.preview, "water")
        XCTAssertEqual(progress.savedPracticeTargetReceipt, row.canonicalTargetReceipt)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DailyStudyLog>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CoinTransactionRecord>()), 0)
        XCTAssertEqual(saved.preview, "об")
    }
    #endif

    @MainActor
    func testAmbientReviewRevokesOnlyTouchedProofAndRetainsLegacyCounters() throws {
        let suite = "test.ambient-review-receipts.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let container = try ModelContainer(
            for: FlashcardProgress.self, DailyStudyLog.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let sha = String(repeating: "a", count: 64)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        func insert(_ id: Int64, proved: Bool) -> FlashcardProgress {
            let card = FlashcardProgress(
                entryId: id, lang: "tg", headword: "об", preview: "water",
                repetitions: 3, intervalDays: 2, nextReviewAt: old, masteryStage: 1,
                stabilityDays: 2, lastReviewedAt: old
            )
            if proved { card.savedPracticeTargetReceipt = "dictionary-review:v1:\(sha):\(id)" }
            context.insert(card)
            return card
        }
        let touched = insert(41, proved: true)
        let ordinary = insert(42, proved: false)
        let untouched = insert(43, proved: true)
        try context.save()
        let touchedID = touched.persistentModelID
        for id: Int64 in [41, 42] {
            settings.recordAmbientReview(
                entryId: id, lang: "tg", headword: "об", preview: "water", knewIt: true, context: context
            )
        }
        XCTAssertEqual(touched.persistentModelID, touchedID)
        XCTAssertNil(touched.savedPracticeTargetReceipt)
        XCTAssertNil(ordinary.savedPracticeTargetReceipt)
        XCTAssertEqual(untouched.savedPracticeTargetReceipt, "dictionary-review:v1:\(sha):43")
        XCTAssertEqual(untouched.masteryStage, 1)
        XCTAssertEqual(untouched.lastReviewedAt, old)
        for card in [touched, ordinary] {
            XCTAssertEqual(card.masteryStage, 2)
            XCTAssertGreaterThan(try XCTUnwrap(card.lastReviewedAt), old)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FlashcardProgress>()), 3)
        let logs = try context.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(logs.reduce(0) { $0 + $1.wordsReviewed }, 2)
        XCTAssertEqual(logs.reduce(0) { $0 + $1.correctReviews }, 2)
        XCTAssertEqual(logs.reduce(0) { $0 + $1.xpEarned }, 16)
        XCTAssertFalse(context.hasChanges)
    }

    @MainActor
    func testBackupMergeRevokesOnlyTouchedSavedPracticeReceipts() throws {
        let container = try ModelContainer(
            for: FavoriteItem.self, FlashcardProgress.self, DailyStudyLog.self, WeeklyChallengeRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let sha = String(repeating: "a", count: 64)
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)

        func save(_ id: Int64, _ preview: String) -> FavoriteItem {
            let row = FavoriteItem(entryId: id, lang: "en", headword: "bank", preview: preview, addedAt: oldDate)
            row.savedPracticeSourceReceipt = "dictionary-entry:v1:\(sha):\(id)"
            context.insert(row)
            return row
        }
        func progress(_ id: Int64) -> FlashcardProgress {
            let row = FlashcardProgress(entryId: id, lang: "tg", headword: "об", preview: "water",
                repetitions: 7, intervalDays: 12, nextReviewAt: oldDate, lastReviewedAt: oldDate)
            row.savedPracticeTargetReceipt = "dictionary-review:v1:\(sha):\(id)"
            context.insert(row)
            return row
        }
        let changedSave = save(41, "river shore")
        let equalSave = save(42, "same gloss")
        let untouchedSave = save(43, "keep gloss")
        let newerProgress = progress(161)
        let olderProgress = progress(162)
        let untouchedProgress = progress(163)
        try context.save()
        let savedID = changedSave.persistentModelID
        let progressID = newerProgress.persistentModelID

        func incomingSave(_ id: Int64, _ preview: String) -> FavoritesBackup.Record {
            .init(entryId: id, lang: "en", headword: "bank", preview: preview, addedAt: 1_700_000_001_000)
        }
        func incomingProgress(_ id: Int64, last: Int64, reps: Int, interval: Int) -> FavoritesBackup.FlashcardRecord {
            .init(entryId: id, lang: "tg", headword: "об", preview: "water", repetitions: reps,
                  intervalDays: interval, easeFactor: 2.5, nextReviewAt: 1_700_000_005_000,
                  masteryStage: 0, stabilityDays: 0, lapses: 0, lastReviewedAt: last, isKnownSkipped: false)
        }
        let count = SettingsStore.importRecords(
            into: context,
            favorites: [incomingSave(41, "financial institution"), incomingSave(42, "same gloss"),
                        incomingSave(44, "new save")],
            flashcards: [incomingProgress(161, last: 1_700_000_001_000, reps: 9, interval: 17),
                         incomingProgress(162, last: 1_699_999_999_000, reps: 2, interval: 1),
                         incomingProgress(164, last: 1_700_000_001_000, reps: 3, interval: 4)],
            dailyLogs: []
        )
        XCTAssertEqual(count, 6)
        XCTAssertEqual(changedSave.persistentModelID, savedID)
        XCTAssertEqual(changedSave.preview, "financial institution")
        XCTAssertEqual(changedSave.addedAt, oldDate)
        XCTAssertNil(changedSave.savedPracticeSourceReceipt)
        XCTAssertEqual(equalSave.preview, "same gloss")
        XCTAssertNil(equalSave.savedPracticeSourceReceipt)
        XCTAssertEqual(untouchedSave.savedPracticeSourceReceipt, "dictionary-entry:v1:\(sha):43")

        XCTAssertEqual(newerProgress.persistentModelID, progressID)
        XCTAssertEqual(newerProgress.repetitions, 9)
        XCTAssertEqual(newerProgress.intervalDays, 17)
        XCTAssertNil(newerProgress.savedPracticeTargetReceipt)
        XCTAssertEqual(olderProgress.repetitions, 7)
        XCTAssertEqual(olderProgress.intervalDays, 12)
        XCTAssertEqual(olderProgress.nextReviewAt, oldDate)
        XCTAssertNil(olderProgress.savedPracticeTargetReceipt)
        XCTAssertEqual(untouchedProgress.savedPracticeTargetReceipt, "dictionary-review:v1:\(sha):163")

        let saved = try context.fetch(FetchDescriptor<FavoriteItem>())
        let cards = try context.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(Set(saved.map(\.entryId)), [41, 42, 43, 44])
        XCTAssertEqual(Set(cards.map(\.entryId)), [161, 162, 163, 164])
        XCTAssertNil(try XCTUnwrap(saved.first { $0.entryId == 44 }).savedPracticeSourceReceipt)
        XCTAssertNil(try XCTUnwrap(cards.first { $0.entryId == 164 }).savedPracticeTargetReceipt)
        XCTAssertFalse(context.hasChanges)
    }

    #if DEBUG
    @MainActor
    func testWitnessedDeckPreservesUnprovedCanonicalProgressAndRejectsStaleOrigin() async throws {
        let suite = "test.witnessed-deck.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let mode = settings.studyMode
        let container = try ModelContainer(for: FavoriteItem.self, FlashcardProgress.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let origin = SavedWordProfileOrigin(profileID: settings.activeProfile.id,
            activation: settings.savedWordActivation, containerID: ObjectIdentifier(container))
        let sha = String(repeating: "a", count: 64)
        let saved = FavoriteItem(entryId: 41, lang: "en", headword: "water", preview: "об")
        saved.savedPracticeSourceReceipt = "dictionary-entry:v1:\(sha):41"
        context.insert(saved)
        try context.save()
        let card = WordCardCandidate(entryId: 161, language: .tajik, headword: "об", preview: "water",
            pos: .noun, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        let row = DictionaryRepository.WitnessedSavedWordGameRow(sourceEntryID: 41, card: card,
            canonicalTargetReceipt: "dictionary-review:v1:\(sha):161")
        func inspect(invalidate: Bool = false) async -> [DictionaryRepository.WitnessedSavedWordGameRow]? {
            await WitnessedSavedWordGameDeck.resolveOriginal(origin: origin, contextID: ObjectIdentifier(context),
                settings: settings, context: context, mode: mode, isOriginalSavedRound: { true }) { sources in
                XCTAssertEqual(sources, [.init(entryID: 41, receipt: "dictionary-entry:v1:\(sha):41")])
                if invalidate { settings.invalidateSavedWordRoutes() }
                return [row]
            }
        }
        let fresh = await inspect()
        XCTAssertEqual(fresh?.map(\.sourceEntryID), [41])
        XCTAssertEqual(fresh?.map { $0.card.entryId }, [161])
        let old = FlashcardProgress(entryId: 161, lang: "tg", headword: "old", preview: "old", repetitions: 4)
        context.insert(old)
        try context.save()
        let unresolved = await inspect()
        XCTAssertEqual(unresolved?.count, 0)
        old.savedPracticeTargetReceipt = "dictionary-review:v1:\(sha):41"
        try context.save()
        let wrongTarget = await inspect()
        XCTAssertEqual(wrongTarget?.count, 0)
        old.savedPracticeTargetReceipt = row.canonicalTargetReceipt
        try context.save()
        let verified = await inspect()
        XCTAssertEqual(verified?.count, 1)
        let stale = await inspect(invalidate: true)
        XCTAssertNil(stale)
        XCTAssertEqual(old.repetitions, 4)
        XCTAssertEqual(old.headword, "old")
        XCTAssertEqual(saved.preview, "об")
        XCTAssertFalse(context.hasChanges)
    }

    #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
    @MainActor
    func testPrivatePinnedSavedPracticeCommitsOnceAndPreservesUnprovedCollision() async throws {
        typealias Deck = WitnessedSavedWordGameDeck
        let sha = "5b41eb6be5eeb6c3210c2c48bbe0f2e890c1f6301b13da57f946d6086c8e4303"
        let repository = try DictionaryRepository(witnessedBundledSHA256: sha, expectedBytes: 43_282_432)
        let mode = DictionaryMode.tjEn
        let suite = "test.pinned-saved-practice.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.studyMode = mode

        let result = try await repository.search(query: "water", mode: mode)
        let hit = try XCTUnwrap(result.results.first { $0.language == .english && $0.headword == "water" })
        let fetched = try await repository.witnessedDetailForSaving(id: hit.id, mode: mode)
        let loaded = try XCTUnwrap(fetched)
        let entry = loaded.detail.entry
        XCTAssertEqual(entry.id, hit.id)
        XCTAssertEqual(entry.language, .english)
        XCTAssertEqual(loaded.sourceReceipt, "dictionary-entry:v1:\(sha):\(entry.id)")

        func makeContainer() throws -> ModelContainer {
            try ModelContainer(for: FavoriteItem.self, FlashcardProgress.self,
                DailyStudyLog.self, CoinTransactionRecord.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        }
        func origin(for container: ModelContainer) -> SavedWordProfileOrigin {
            .init(profileID: settings.activeProfile.id, activation: settings.savedWordActivation,
                  containerID: ObjectIdentifier(container))
        }
        func save(in container: ModelContainer) -> Bool {
            let target = mode.translationTarget(for: entry.language)
            let preview = (loaded.detail.translations[target] ?? [])
                .prefix(4).map(\.headword).joined(separator: ", ")
            let favorite = FavoriteItem(entryId: entry.id, lang: entry.language.rawValue,
                headword: entry.headword, preview: preview)
            favorite.savedPracticeSourceReceipt = loaded.sourceReceipt
            return WitnessedFavoriteWriter.insertFresh(favorite, origin: origin(for: container),
                capturedContextID: ObjectIdentifier(container.mainContext),
                settings: settings, context: container.mainContext)
        }

        let clean = try makeContainer()
        let context = clean.mainContext
        XCTAssertTrue(save(in: clean))
        XCTAssertFalse(save(in: clean))
        let saved = try XCTUnwrap(context.fetch(FetchDescriptor<FavoriteItem>()).first)
        XCTAssertEqual(saved.savedPracticeSourceReceipt, loaded.sourceReceipt)

        let generation = UUID()
        let resolved = await Deck.resolve(origin: origin(for: clean), contextID: ObjectIdentifier(context),
            settings: settings, context: context, mode: mode, repository: repository,
            isOriginalSavedRound: { true })
        XCTAssertEqual(resolved?.count, 1)
        let row = try XCTUnwrap(resolved?.first)
        let targetID = row.card.entryId
        XCTAssertEqual(row.sourceEntryID, entry.id)
        XCTAssertNotEqual(targetID, entry.id)
        XCTAssertEqual(row.card.language, .tajik)
        XCTAssertEqual(row.card.headword, "об")
        XCTAssertEqual(row.canonicalTargetReceipt, "dictionary-review:v1:\(sha):\(targetID)")
        let scope = Deck.ClassicScope(origin: origin(for: clean), context: context, settings: settings,
            mode: mode, viewGeneration: generation)
        let inspected = await Deck.inspectClassicOffer(sourceID: entry.id, targetID: targetID,
            scope: scope, settings: settings, context: context, repository: repository,
            isOriginalClassicView: { $0 == generation })
        let offer = try XCTUnwrap(inspected)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let committed = await Deck.commitClassicRating(offer, rating: .good, now: now,
            settings: settings, context: context, isOriginalClassicView: { $0 == generation })
        XCTAssertTrue(committed)
        let progress = try XCTUnwrap(context.fetch(FetchDescriptor<FlashcardProgress>()).first)
        let expected = FsrsScheduler.review(current: FsrsState(), rating: .good, elapsedDays: 0,
            now: now, context: ReviewContext(skill: .recognition))
        XCTAssertEqual(progress.entryId, targetID)
        XCTAssertEqual(progress.savedPracticeTargetReceipt, row.canonicalTargetReceipt)
        XCTAssertEqual(progress.lastReviewedAt, now)
        XCTAssertEqual(progress.nextReviewAt, expected.nextReviewAt)
        XCTAssertEqual(progress.repetitions, expected.state.reps)
        XCTAssertEqual(progress.recognitionReps, expected.state.recognitionReps)
        let committedSnapshot = progress.snapshot
        let replay = await Deck.commitClassicRating(offer, rating: .good, now: now.addingTimeInterval(1),
            settings: settings, context: context, isOriginalClassicView: { $0 == generation })
        XCTAssertFalse(replay)
        XCTAssertEqual(progress.snapshot, committedSnapshot)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FlashcardProgress>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 1)

        let blocked = try makeContainer()
        let blockedContext = blocked.mainContext
        let old = FlashcardProgress(entryId: targetID, lang: row.card.language.rawValue,
            headword: row.card.headword, preview: row.card.preview,
            repetitions: 7, intervalDays: 12, easeFactor: 2.2,
            nextReviewAt: now.addingTimeInterval(12 * 86_400), masteryStage: 2,
            lastReviewedAt: now.addingTimeInterval(-86_400), recognitionReps: 6)
        blockedContext.insert(old)
        try blockedContext.save()
        let oldID = old.persistentModelID
        let oldSnapshot = old.snapshot
        XCTAssertTrue(save(in: blocked))
        let rejectedDeck = await Deck.resolve(origin: origin(for: blocked),
            contextID: ObjectIdentifier(blockedContext), settings: settings, context: blockedContext,
            mode: mode, repository: repository, isOriginalSavedRound: { true })
        XCTAssertEqual(rejectedDeck?.count, 0)
        let blockedGeneration = UUID()
        let blockedScope = Deck.ClassicScope(origin: origin(for: blocked), context: blockedContext,
            settings: settings, mode: mode, viewGeneration: blockedGeneration)
        let rejectedOffer = await Deck.inspectClassicOffer(sourceID: entry.id, targetID: targetID,
            scope: blockedScope, settings: settings, context: blockedContext, repository: repository,
            isOriginalClassicView: { $0 == blockedGeneration })
        XCTAssertNil(rejectedOffer)
        let preserved = try XCTUnwrap(blockedContext.fetch(FetchDescriptor<FlashcardProgress>()).first)
        XCTAssertEqual(preserved.persistentModelID, oldID)
        XCTAssertEqual(preserved.snapshot, oldSnapshot)
        XCTAssertEqual(preserved.headword, row.card.headword)
        XCTAssertEqual(preserved.preview, row.card.preview)
        XCTAssertEqual(preserved.intervalDays, 12)
        XCTAssertEqual(preserved.easeFactor, 2.2)
        XCTAssertEqual(preserved.recognitionReps, 6)
        XCTAssertNil(preserved.savedPracticeTargetReceipt)
        XCTAssertEqual(try blockedContext.fetchCount(FetchDescriptor<FlashcardProgress>()), 1)
        XCTAssertEqual(try blockedContext.fetchCount(FetchDescriptor<FavoriteItem>()), 1)

        for testContext in [context, blockedContext] {
            XCTAssertEqual(try testContext.fetchCount(FetchDescriptor<DailyStudyLog>()), 0)
            XCTAssertEqual(try testContext.fetchCount(FetchDescriptor<CoinTransactionRecord>()), 0)
            XCTAssertFalse(testContext.hasChanges)
        }
    }

    func testPrivateWitnessRetainsSourceAddressWhileResolvingActualCanonicalEntry() async throws {
        let sha = "5b41eb6be5eeb6c3210c2c48bbe0f2e890c1f6301b13da57f946d6086c8e4303"
        let repository = try DictionaryRepository(witnessedBundledSHA256: sha, expectedBytes: 43_282_432)
        let search = try await repository.search(query: "water", mode: .tjEn)
        let english = try XCTUnwrap(search.results.first { $0.language == .english && $0.headword == "water" })
        let proved = try await repository.witnessedSavedWordGameRows(
            sources: [.init(entryID: english.id, receipt: "dictionary-entry:v1:\(sha):\(english.id)")], mode: .tjEn)
        let row = try XCTUnwrap(proved?.first)
        XCTAssertEqual(row.sourceEntryID, english.id)
        XCTAssertNotEqual(row.card.entryId, english.id)
        XCTAssertEqual(row.card.headword, "об")
        XCTAssertEqual(row.canonicalTargetReceipt, "dictionary-review:v1:\(sha):\(row.card.entryId)")
        let wrong = try await repository.witnessedSavedWordGameRows(
            sources: [.init(entryID: english.id, receipt: nil)], mode: .tjEn)
        XCTAssertEqual(wrong?.count, 0)
    }
    #endif
    #endif

    #if DEBUG
    @MainActor
    func testWitnessedFavoriteInsertionPreservesCollisionAndRejectsStaleOrigin() throws {
        let suite = "test.witnessed-favorite.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let container = try ModelContainer(
            for: FavoriteItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let profile = settings.activeProfile.id
        let origin = SavedWordProfileOrigin(
            profileID: profile, activation: settings.savedWordActivation,
            containerID: ObjectIdentifier(container)
        )
        let legacy = FavoriteItem(entryId: 41, lang: "en", headword: "bank", preview: "river shore")
        context.insert(legacy)
        try context.save()
        let legacyID = legacy.persistentModelID
        for id: Int64 in [41, 73, 99] { settings.recordDeletedFavoriteId(id, profileId: profile) }
        func insert(_ id: Int64) -> Bool {
            let proposal = FavoriteItem(entryId: id, lang: "en", headword: "bank", preview: "financial institution")
            proposal.savedPracticeSourceReceipt = "dictionary-entry:v1:\(String(repeating: "a", count: 64)):\(id)"
            return WitnessedFavoriteWriter.insertFresh(
                proposal, origin: origin, capturedContextID: ObjectIdentifier(context),
                settings: settings, context: context
            )
        }
        XCTAssertFalse(insert(41))
        XCTAssertTrue(insert(73))
        settings.invalidateSavedWordRoutes()
        XCTAssertFalse(insert(99))

        let rows = try context.fetch(FetchDescriptor<FavoriteItem>())
        XCTAssertEqual(Set(rows.map(\.entryId)), [41, 73])
        let preserved = try XCTUnwrap(rows.first { $0.entryId == 41 })
        XCTAssertEqual(preserved.persistentModelID, legacyID)
        XCTAssertEqual(preserved.preview, "river shore")
        XCTAssertNil(preserved.savedPracticeSourceReceipt)
        XCTAssertEqual(rows.first { $0.entryId == 73 }?.savedPracticeSourceReceipt,
                       "dictionary-entry:v1:\(String(repeating: "a", count: 64)):73")
        XCTAssertEqual(settings.deletedFavoriteIds(for: profile), [41, 99])
        XCTAssertFalse(context.hasChanges)
    }
    #endif

    #if DEBUG
    func testBundleWitnessRejectsMalformedExpectation() {
        XCTAssertThrowsError(try DictionaryRepository(witnessedBundledSHA256: "invalid", expectedBytes: 43_282_432)) {
            XCTAssertEqual($0 as? SQLiteDatabase.BundledWitnessError, .invalidExpectation)
        }
    }

    #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
    func testPrivateBundleWitnessRejectsWrongSizeAndDigestAndQueriesOnMatch() async throws {
        let sha = "5b41eb6be5eeb6c3210c2c48bbe0f2e890c1f6301b13da57f946d6086c8e4303"
        let bytes: Int64 = 43_282_432
        XCTAssertThrowsError(try DictionaryRepository(witnessedBundledSHA256: sha, expectedBytes: bytes + 1)) {
            XCTAssertEqual($0 as? SQLiteDatabase.BundledWitnessError, .lengthMismatch)
        }
        XCTAssertThrowsError(try DictionaryRepository(
            witnessedBundledSHA256: String(repeating: "0", count: 64), expectedBytes: bytes
        )) {
            XCTAssertEqual($0 as? SQLiteDatabase.BundledWitnessError, .digestMismatch)
        }
        let repo = try DictionaryRepository(witnessedBundledSHA256: sha, expectedBytes: bytes)
        let result = try await repo.search(query: "об", mode: .tjEn)
        XCTAssertTrue(result.results.contains { $0.headword == "об" && $0.language == .tajik })
    }
    #else
    func testBundleWitnessDoesNotAuthorizeAnUnsupportedRuntime() {
        XCTAssertThrowsError(try DictionaryRepository(
            witnessedBundledSHA256: String(repeating: "0", count: 64), expectedBytes: 43_282_432
        )) {
            XCTAssertEqual($0 as? SQLiteDatabase.BundledWitnessError, .unsupportedRuntime)
        }
    }
    #endif
    #endif

    @MainActor
    func testSavedPresentationRetainsOriginalEvenWhenNumericIDIsReused() throws {
        let suite = "test.saved-snapshot.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let container = try ModelContainer(for: FavoriteItem.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let row = FavoriteItem(entryId: 42, lang: "en", headword: "bank", preview: "river shore")
        context.insert(row)
        try context.save()

        let origin = SavedWordProfileOrigin(profileID: settings.activeProfile.id,
            activation: settings.savedWordActivation, containerID: ObjectIdentifier(container))
        let captured = SavedWordSnapshot(row)
        let reusedID = FavoriteItem(entryId: 42, lang: "en", headword: "bank", preview: "financial institution")
        XCTAssertEqual(row.entryId, reusedID.entryId)
        XCTAssertNotEqual(captured, SavedWordSnapshot(reusedID))
        let shown = try XCTUnwrap(SavedWordPresentation.admit(captured, from: origin,
            settings: settings, context: context))
        XCTAssertEqual(shown.snapshot.preview, "river shore")
        XCTAssertEqual(shown.snapshot.headword, "bank")
        XCTAssertEqual(shown.snapshot.languageCode, "en")
        XCTAssertEqual(try context.fetch(FetchDescriptor<FavoriteItem>()).map(\.preview), ["river shore"])
        XCTAssertFalse(context.hasChanges)
    }

    @MainActor
    func testSavedPresentationRejectsStaleProfileContainerAndSameProfileInvalidation() throws {
        let suite = "test.saved-snapshot-origin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profileA = settings.activeProfile.id
        let profileB = try XCTUnwrap(settings.addProfile(name: "Learner B", avatar: "", colorHex: "", switchToNew: false))
        let sharedConfig = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: FavoriteItem.self, configurations: sharedConfig)
        let another = try ModelContainer(for: FavoriteItem.self, configurations: sharedConfig)
        let context = container.mainContext
        let row = FavoriteItem(entryId: 42, lang: "en", headword: "bank", preview: "river shore")
        let snapshot = SavedWordSnapshot(row)
        func origin() -> SavedWordProfileOrigin {
            SavedWordProfileOrigin(profileID: profileA, activation: settings.savedWordActivation,
                                   containerID: ObjectIdentifier(container))
        }
        let original = origin()
        let open = try XCTUnwrap(SavedWordPresentation.admit(snapshot, from: original, settings: settings, context: context))
        XCTAssertNil(SavedWordPresentation.admit(snapshot, from: nil, settings: settings, context: context))
        XCTAssertNil(SavedWordPresentation.admit(snapshot, from: original, settings: settings, context: another.mainContext))
        let sameTime = Date(timeIntervalSince1970: 100)
        settings.switchProfile(to: profileB.id, now: sameTime)
        XCTAssertFalse(open.isCurrent(settings: settings, context: context))
        settings.switchProfile(to: profileA, now: sameTime)
        XCTAssertNil(SavedWordPresentation.admit(snapshot, from: original, settings: settings, context: context))
        let beforeRestore = origin()
        XCTAssertNotNil(SavedWordPresentation.admit(snapshot, from: beforeRestore, settings: settings, context: context))
        settings.invalidateSavedWordRoutes()
        XCTAssertEqual(settings.activeProfile.id, profileA)
        XCTAssertNil(SavedWordPresentation.admit(snapshot, from: beforeRestore, settings: settings, context: context))
    }

    @MainActor
    func testStoredWordMutationsRejectStaleOriginAndPreserveCorrectTombstoneProfile() throws {
        let suite = "test.saved-mutations.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profileA = settings.activeProfile.id
        let profileB = try XCTUnwrap(settings.addProfile(name: "Learner B", avatar: "", colorHex: "", switchToNew: false))
        let container = try ModelContainer(for: FavoriteItem.self, FlashcardProgress.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let item = FavoriteItem(entryId: 42, lang: "en", headword: "bank", preview: "river shore")
        let card = FlashcardProgress(entryId: 42, lang: "en", headword: "bank", preview: "  ")
        context.insert(item)
        context.insert(card)
        try context.save()

        func origin() -> SavedWordProfileOrigin {
            SavedWordProfileOrigin(profileID: profileA, activation: settings.savedWordActivation,
                                   containerID: ObjectIdentifier(container))
        }
        func removeTarget(_ from: SavedWordProfileOrigin) -> StoredWordMutationTarget {
            StoredWordMutationTarget(entryID: item.entryId, persistentID: item.persistentModelID,
                                     snapshot: SavedWordSnapshot(item), origin: from, contextID: ObjectIdentifier(context))
        }
        func pauseTarget(_ from: SavedWordProfileOrigin) -> StoredWordMutationTarget {
            StoredWordMutationTarget(entryID: card.entryId, persistentID: card.persistentModelID,
                                     snapshot: SavedWordSnapshot(card), origin: from, contextID: ObjectIdentifier(context))
        }
        XCTAssertFalse(SavedWordSnapshot(card).hasSavedMeaning)
        let oldRemove = removeTarget(origin())
        let oldPause = pauseTarget(origin())
        settings.switchProfile(to: profileB.id)
        settings.switchProfile(to: profileA)
        oldRemove.removeFavorite(settings: settings, context: context)
        oldPause.toggleSuspended(wasSuspended: false, vocabState: card.vocabState, settings: settings, context: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
        XCTAssertFalse(card.isSuspended)
        XCTAssertTrue(settings.deletedFavoriteIds(for: profileA).isEmpty)
        XCTAssertTrue(settings.deletedFavoriteIds(for: profileB.id).isEmpty)

        let fresh = origin()
        let wrongContext = ModelContext(container)
        removeTarget(fresh).removeFavorite(settings: settings, context: wrongContext)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
        let activePause = pauseTarget(fresh)
        let previousState = card.vocabState
        activePause.toggleSuspended(wasSuspended: false, vocabState: previousState, settings: settings, context: context)
        XCTAssertTrue(card.isSuspended)
        activePause.toggleSuspended(wasSuspended: false, vocabState: previousState, settings: settings, context: context)
        XCTAssertTrue(card.isSuspended)
        removeTarget(fresh).removeFavorite(settings: settings, context: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 0)
        XCTAssertEqual(settings.deletedFavoriteIds(for: profileA), [42])
        XCTAssertTrue(settings.deletedFavoriteIds(for: profileB.id).isEmpty)
    }

    func testEmptySummaryHasNoCorrectAnswers() {
        let summary = WordGameEngine.computeSummary(progress: [], logs: [], dailyGoal: 10)
        XCTAssertEqual(summary.totalReviews, 0)
        XCTAssertEqual(summary.overallAccuracyPercent, 0)
    }

    @MainActor
    func testPendingDailyLogAndAmbientMastery() throws {
        let container = try ModelContainer(for: DailyStudyLog.self, FlashcardProgress.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let first = try DailyStudyLog.forDay("2026-01-01", in: context)
        first.xpEarned = 20
        let next = try DailyStudyLog.forDay("2026-01-01", in: context)
        XCTAssertTrue(first === next)
        XCTAssertEqual(next.xpEarned, 20)
        let suite = "test.ambient.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        for (answer, stage) in [(true, 1), (true, 2), (false, 1)] {
            store.recordAmbientReview(entryId: 1, lang: "tg", headword: "об", preview: "water",
                                      knewIt: answer, context: context)
            let cards = try context.fetch(FetchDescriptor<FlashcardProgress>())
            XCTAssertEqual(cards.map(\.masteryStage), [stage])
        }
    }


    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testNormalizationVectors() throws {
        struct Vector: Decodable { let input: String; let expected: String }
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/normalization_vectors.json")
        let data = try Data(contentsOf: url)
        let vectors = try JSONDecoder().decode([Vector].self, from: data)
        XCTAssertGreaterThanOrEqual(vectors.count, 14)
        for v in vectors {
            XCTAssertEqual(TextNormalizer.searchKey(v.input), v.expected, "Failed for \(v.input)")
        }
    }

    func testSharedSearchGoldenCases() async throws {
        struct GoldenCase: Decodable {
            let mode: String
            let query: String
            let first: [String]
            let previewContains: String?
            let phrasesContain: String?
        }
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/search_golden.json")
        let cases = try JSONDecoder().decode([GoldenCase].self, from: try Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        let repo = try DictionaryRepository()
        for c in cases {
            let mode: DictionaryMode = c.mode == "tjEn" ? .tjEn : .tjRu
            let outcome = try await repo.search(query: c.query, mode: mode)
            let hit = try XCTUnwrap(outcome.results.first, "No results for \(c.query) (\(c.mode))")
            let actual = "\(hit.language.rawValue):\(hit.headword)"
            XCTAssertTrue(c.first.contains(actual), "Golden mismatch for \(c.query): got \(actual), expected \(c.first)")
            if let expectedPreview = c.previewContains {
                XCTAssertTrue(hit.preview.contains(expectedPreview), "Preview mismatch for \(c.query): got \(hit.preview)")
            }
            if let expectedPhrase = c.phrasesContain {
                XCTAssertTrue(
                    outcome.phrases.contains { $0.headword == expectedPhrase },
                    "Expected phrase \(expectedPhrase) in phrases for \(c.query), got \(outcome.phrases.map(\.headword))"
                )
            }
        }
    }

    func testLanguageDetection() {
        XCTAssertEqual(LanguageDetector.candidates(for: "hello"), [.english])
        XCTAssertEqual(LanguageDetector.candidates(for: "ҳафта"), [.tajik])
        XCTAssertEqual(LanguageDetector.candidates(for: "цветок"), [.russian])
        XCTAssertEqual(LanguageDetector.candidates(for: "дар"), [.tajik, .russian])
        XCTAssertEqual(LanguageDetector.candidates(for: "123"), Set(Language.allCases))
    }

    func testMixedLanguageSearchAndNormalizationInBundledDatabase() async throws {
        let repo = try DictionaryRepository()

        let darOutcome = try await repo.search(query: "дар", mode: .tjRu)
        let exactDar = darOutcome.results.filter { $0.headword == "дар" }
        XCTAssertTrue(exactDar.contains { $0.language == .tajik })
        XCTAssertTrue(exactDar.contains { $0.language == .russian && $0.preview.contains("тӯҳфа") })

        let foldedOutcome = try await repo.search(query: "хурдан", mode: .tjRu)
        XCTAssertTrue(foldedOutcome.results.contains { $0.language == .tajik && $0.headword == "хӯрдан" })

        let englishOutcome = try await repo.search(query: "go", mode: .tjEn)
        XCTAssertTrue(englishOutcome.results.contains { $0.language == .english && $0.headword == "to go" })

        let wrongMode = try await repo.search(query: "go", mode: .tjRu)
        XCTAssertTrue(wrongMode.results.isEmpty)
        XCTAssertEqual(wrongMode.suggestedMode, .tjEn)
    }

    func testStemmingFuzzyFallbackAndTopics() async throws {
        let repo = try DictionaryRepository()

        let stemOutcome = try await repo.search(query: "хонаҳо", mode: .tjRu)
        XCTAssertEqual(stemOutcome.matchType, .stem)
        XCTAssertTrue(stemOutcome.results.contains { $0.headword == "хона" })

        let verbOutcome = try await repo.search(query: "меравам", mode: .tjRu)
        XCTAssertEqual(verbOutcome.matchType, .stem)
        XCTAssertTrue(verbOutcome.results.contains { $0.headword == "рафтан" })

        let fuzzyOutcome = try await repo.search(query: "саоом", mode: .tjRu)
        XCTAssertEqual(fuzzyOutcome.matchType, .fuzzy)
        XCTAssertTrue(fuzzyOutcome.results.contains { $0.headword == "салом" })

        let topics = try await repo.topics()
        XCTAssertFalse(topics.isEmpty)
        XCTAssertTrue(topics.contains { $0.topic == "verbs" })
    }

    func testPhraseFallbackAndDedupedPreviews() async throws {
        let repo = try DictionaryRepository()

        // Phrases that aren't entries fall back to word-by-word lookups in query order.
        // ("добрый день" and "good morning" are dictionary entries since the collocation batch,
        // so they now resolve directly; these pairs still have no phrase entry.)
        let ru = try await repo.search(query: "хороший день", mode: .tjRu)
        XCTAssertEqual(ru.matchType, .words)
        XCTAssertEqual(ru.results.prefix(2).map(\.headword), ["хороший", "день"])

        let en = try await repo.search(query: "red car", mode: .tjEn)
        XCTAssertEqual(en.matchType, .words)
        XCTAssertTrue(en.results.contains { $0.headword == "red" })
        XCTAssertTrue(en.results.contains { $0.headword == "car" })

        // Two Tajik homographs "ташаккур" must not show up twice in the preview.
        let thanks = try await repo.search(query: "спасибо", mode: .tjRu)
        let preview = try XCTUnwrap(thanks.results.first { $0.headword == "спасибо" }).preview
        let parts = preview.components(separatedBy: ", ")
        XCTAssertEqual(parts.count, Set(parts).count, "duplicate words in preview: \(preview)")
        XCTAssertTrue(parts.contains("ташаккур"))
    }

    func testFlashcardSchedulerSm2Intervals() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let (first, _) = FlashcardScheduler.next(current: FlashcardState(), rating: .good, now: now)
        XCTAssertEqual(first.repetitions, 1)
        XCTAssertEqual(first.intervalDays, 1)

        let (second, _) = FlashcardScheduler.next(current: first, rating: .good, now: now)
        XCTAssertEqual(second.repetitions, 2)
        XCTAssertEqual(second.intervalDays, 6)

        let (third, dueThird) = FlashcardScheduler.next(current: second, rating: .easy, now: now)
        XCTAssertEqual(third.repetitions, 3)
        XCTAssertGreaterThan(third.intervalDays, 6)
        XCTAssertGreaterThan(dueThird, now)

        let (reset, _) = FlashcardScheduler.next(current: third, rating: .again, now: now)
        XCTAssertEqual(reset.repetitions, 0)
        XCTAssertEqual(reset.intervalDays, 0)
    }

    func testFavoritesBackupRoundTripAndDeepLinks() throws {
        let records = [
            FavoritesBackup.Record(
                entryId: 42,
                lang: "tg",
                headword: "китоб",
                preview: "книга; book",
                addedAt: 1_731_000_000_000
            ),
            FavoritesBackup.Record(
                entryId: 108,
                lang: "ru",
                headword: "здравствуйте",
                preview: "салом",
                addedAt: 1_731_000_001_000
            ),
        ]
        let encoded = try FavoritesBackup.encodeRecords(records, exportedAtMs: 1_731_000_002_000)
        let decoded = try FavoritesBackup.decodeRecords(from: encoded)
        XCTAssertEqual(records, decoded)

        XCTAssertEqual(
            SpotlightIndexer.entryId(from: URL(string: "tajikdictionary://entry/42")!),
            42
        )
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: "tj.tajikdictionary.entry.231"]
        XCTAssertEqual(SpotlightIndexer.entryId(from: activity), 231)
    }

    func testWordGameQueueAndPeriodicScheduling() {
        let now = Date(timeIntervalSince1970: 1_731_000_000)
        let candidates = [
            WordCardCandidate(entryId: 1, language: .tajik, headword: "салом", preview: "привет", pos: .interjection, frequency: 100, topic: "greetings", exampleTg: "Салом, дӯстам!", examplePartner: "Привет, друг!"),
            WordCardCandidate(entryId: 2, language: .tajik, headword: "хӯрдан", preview: "есть", pos: .verb, frequency: 90, topic: "verbs", exampleTg: nil, examplePartner: nil),
            WordCardCandidate(entryId: 3, language: .tajik, headword: "китоб", preview: "книга", pos: .noun, frequency: 80, topic: "education", exampleTg: nil, examplePartner: nil),
            WordCardCandidate(entryId: 4, language: .tajik, headword: "об", preview: "вода", pos: .noun, frequency: 95, topic: "food", exampleTg: nil, examplePartner: nil),
        ]

        // Entry 2 is overdue, others are new; due word must appear in queue alongside high-frequency new words.
        let overdue = WordProgressSnapshot(
            entryId: 2,
            masteryStage: 1,
            stabilityDays: 1.0,
            repetitions: 1,
            lapses: 0,
            lastReviewedAt: now.addingTimeInterval(-3 * WordGameEngine.daySeconds),
            nextReviewAt: now.addingTimeInterval(-2 * WordGameEngine.daySeconds)
        )
        let queue = WordGameEngine.buildRoundQueue(
            candidates: candidates,
            progressById: [2: overdue],
            now: now,
            roundSize: 3
        )
        XCTAssertEqual(queue.count, 3)
        XCTAssertTrue(queue.contains { $0.entryId == 2 })
        XCTAssertTrue(queue.contains { $0.entryId == 1 })

        // Fast correct answer grows stability & advances mastery stage.
        let (good, xpGood, newlyLearned) = WordGameEngine.evaluateAnswer(
            existing: nil,
            entryId: 1,
            isCorrect: true,
            usedHintOrNearMiss: false,
            responseMs: 2_500,
            wasRetriedInRound: false,
            now: now
        )
        XCTAssertTrue(newlyLearned)
        XCTAssertEqual(xpGood, 15)
        XCTAssertEqual(good.masteryStage, 1)
        XCTAssertGreaterThan(good.stabilityDays, 1.0)

        // Wrong answer drops stability and increments lapses, and re-insert offset stays bounded.
        let (missed, xpMissed, _) = WordGameEngine.evaluateAnswer(
            existing: good,
            entryId: 1,
            isCorrect: false,
            usedHintOrNearMiss: false,
            responseMs: 6_000,
            wasRetriedInRound: false,
            now: now
        )
        XCTAssertEqual(xpMissed, 0)
        XCTAssertEqual(missed.lapses, 1)
        XCTAssertLessThan(missed.stabilityDays, good.stabilityDays)
        XCTAssertEqual(WordGameEngine.reinsertIndex(remainingCount: 5), 3)
        XCTAssertEqual(WordGameEngine.reinsertIndex(remainingCount: 1), 1)

        // Tajik letter folding near-miss detection.
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "хӯрдан", target: "хӯрдан"), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "хурдан", target: "хӯрдан"), .tajikLetterNearMiss(target: "хӯрдан"))
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "китоб", target: "хӯрдан"), .wrong)
    }

    func testCore07TypedClozeSyntheticAcceptance() {
        let alternate = ["zeti mu'ra"]

        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "  ZETI   MU’RA  ", target: "mava", acceptedAnswers: alternate),
            .exact
        )
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "zeti mu'ra", target: "mava", acceptedAnswers: []),
            .wrong
        )
        XCTAssertNotEqual(
            WordGameEngine.checkTypedAnswer(input: "zeti mu'va", target: "mava", acceptedAnswers: alternate),
            .exact
        )
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "  ", target: "mava", acceptedAnswers: alternate),
            .wrong
        )
    }

    func testCore07SenseScopedAlternateTypedAnswersIsolation() {
        let sense1 = WordCardCandidate(
            entryId: 9001,
            language: .tajik,
            headword: "дар",
            preview: "door",
            pos: .noun,
            frequency: 95,
            topic: "home",
            exampleTg: nil,
            examplePartner: nil,
            clozeEn: "Please close the {{door}} behind you.",
            clozeAcceptedEn: ["gate", "entryway"]
        )
        let sense2 = WordCardCandidate(
            entryId: 9002,
            language: .tajik,
            headword: "дар",
            preview: "in",
            pos: .preposition,
            frequency: 98,
            topic: "grammar",
            exampleTg: nil,
            examplePartner: nil,
            clozeEn: "The book is {{in}} the bag.",
            clozeAcceptedEn: ["inside", "within"]
        )

        let items = WordGameEngine.makeRoundItems(
            selected: [sense1, sense2],
            allPool: [sense1, sense2],
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .tjEn
        )
        XCTAssertEqual(items.count, 2)
        let sense1Item = items[0]
        let sense2Item = items[1]

        // Sense 1 alternates accepted on Sense 1, rejected on Sense 2.
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "gate", target: sense1Item.targetAnswer, acceptedAnswers: sense1Item.acceptedAnswers),
            .exact
        )
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "inside", target: sense1Item.targetAnswer, acceptedAnswers: sense1Item.acceptedAnswers),
            .wrong
        )

        // Sense 2 alternates accepted on Sense 2, rejected on Sense 1.
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "inside", target: sense2Item.targetAnswer, acceptedAnswers: sense2Item.acceptedAnswers),
            .exact
        )
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "gate", target: sense2Item.targetAnswer, acceptedAnswers: sense2Item.acceptedAnswers),
            .wrong
        )
    }

    func testWordGameClozeAndSummaryStreak() {
        let cloze = WordGameEngine.makeClozeSentence(exampleTg: "Салом, дӯстам!", targetHeadword: "салом")
        XCTAssertEqual(cloze, "____, дӯстам!")

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 1_731_628_800) // 2024-11-15
        let yesterday = today.addingTimeInterval(-WordGameEngine.daySeconds)

        let logs = [
            DailyStudySnapshot(dateKey: WordGameEngine.dateKey(for: yesterday, calendar: cal), wordsReviewed: 10, wordsLearned: 4, xpEarned: 110, roundsCompleted: 1),
            DailyStudySnapshot(dateKey: WordGameEngine.dateKey(for: today, calendar: cal), wordsReviewed: 5, wordsLearned: 2, xpEarned: 60, roundsCompleted: 0),
        ]
        let summary = WordGameEngine.computeSummary(
            progress: [
                WordProgressSnapshot(entryId: 1, masteryStage: 4, stabilityDays: 14, lastReviewedAt: today, nextReviewAt: today.addingTimeInterval(14 * WordGameEngine.daySeconds)),
            ],
            logs: logs,
            dailyGoal: 10,
            now: today,
            calendar: cal
        )
        XCTAssertEqual(summary.currentStreakDays, 2)
        XCTAssertEqual(summary.totalXp, 170)
        XCTAssertEqual(summary.level, 2)
        XCTAssertEqual(summary.masteredCount, 1)
    }

    func testZipfTextCoveragePlacementAndStudyAnalytics() {
        XCTAssertEqual(WordGameEngine.textRecognitionPercent(effectiveKnownWords: 0), 0)
        let pct100 = WordGameEngine.textRecognitionPercent(effectiveKnownWords: 100)
        let pct500 = WordGameEngine.textRecognitionPercent(effectiveKnownWords: 500)
        let pct2000 = WordGameEngine.textRecognitionPercent(effectiveKnownWords: 2000)
        XCTAssertTrue(pct100 > 25 && pct100 < 40)
        XCTAssertTrue(pct500 > pct100 && pct500 < pct2000)
        XCTAssertTrue(pct2000 > 80)

        let tier1 = WordCardCandidate(entryId: 10, language: .tajik, headword: "салом", preview: "hello", pos: .interjection, frequency: 95, topic: nil, exampleTg: nil, examplePartner: nil)
        let tier2 = WordCardCandidate(entryId: 11, language: .tajik, headword: "китоб", preview: "book", pos: .noun, frequency: 84, topic: nil, exampleTg: nil, examplePartner: nil)
        let tier3 = WordCardCandidate(entryId: 12, language: .tajik, headword: "андеша", preview: "thought", pos: .noun, frequency: 74, topic: nil, exampleTg: nil, examplePartner: nil)
        let tier4 = WordCardCandidate(entryId: 13, language: .tajik, headword: "камолот", preview: "perfection", pos: .noun, frequency: 52, topic: nil, exampleTg: nil, examplePartner: nil)

        let answers = [
            PlacementAnswer(question: PlacementQuestion(candidate: tier1, tier: 1, choices: []), isCorrect: true),
            PlacementAnswer(question: PlacementQuestion(candidate: tier2, tier: 2, choices: []), isCorrect: true),
            PlacementAnswer(question: PlacementQuestion(candidate: tier3, tier: 3, choices: []), isCorrect: false),
            PlacementAnswer(question: PlacementQuestion(candidate: tier4, tier: 4, choices: []), isCorrect: false),
        ]
        let placement = WordGameEngine.evaluatePlacement(answers: answers)
        XCTAssertEqual(placement.cefrLevel, .a2)
        XCTAssertEqual(placement.knownEntryIds, [10, 11])
        XCTAssertEqual(placement.focusEntryIds, [12, 13])

        XCTAssertEqual(WordGameEngine.formatStudyDuration(seconds: 45), "45s")
        XCTAssertEqual(WordGameEngine.formatStudyDuration(seconds: 1800), "30m")
        XCTAssertEqual(WordGameEngine.formatStudyDuration(seconds: 5400), "1h 30m")

        // Frontier queue prioritizes words <= targetMaxFrequency (e.g. 82 for A2).
        let queue = WordGameEngine.buildRoundQueue(
            candidates: [tier1, tier2, tier3, tier4],
            progressById: [:],
            roundSize: 2,
            targetMaxFrequency: 82
        )
        XCTAssertEqual(queue.map(\.entryId), [12, 13])

        // Whole-word cloze matching must not match short targets inside longer words.
        XCTAssertNil(WordGameEngine.makeClozeSentence(exampleTg: "Китобхона калон аст.", targetHeadword: "он"))
        XCTAssertEqual(WordGameEngine.makeClozeSentence(exampleTg: "Он китоб хуб аст.", targetHeadword: "он"), "____ китоб хуб аст.")

        // Due & weak decks filter properly.
        let now = Date(timeIntervalSince1970: 1_731_000_000)
        let weakSnapshot = WordProgressSnapshot(
            entryId: 12,
            masteryStage: 1,
            stabilityDays: 0.5,
            repetitions: 2,
            lapses: 2,
            lastReviewedAt: now.addingTimeInterval(-WordGameEngine.daySeconds),
            nextReviewAt: now.addingTimeInterval(-100),
            isKnownSkipped: false
        )
        let dueOnly = WordGameEngine.buildDueRoundQueue(candidates: [tier1, tier2, tier3, tier4], progressById: [12: weakSnapshot], now: now)
        XCTAssertEqual(dueOnly.map(\.entryId), [12])
        let weakOnly = WordGameEngine.buildWeakRoundQueue(candidates: [tier1, tier2, tier3, tier4], progressById: [12: weakSnapshot])
        XCTAssertEqual(weakOnly.map(\.entryId), [12])

        // Classic flashcard grading advances masteryStage & XP.
        let classicEval = WordGameEngine.evaluateClassicFlashcard(
            existing: nil,
            entryId: 10,
            rating: .good,
            intervalDays: 1,
            nextDue: now.addingTimeInterval(WordGameEngine.daySeconds),
            now: now
        )
        XCTAssertEqual(classicEval.updated.masteryStage, 1)
        XCTAssertTrue(classicEval.newlyLearned)
        XCTAssertEqual(classicEval.xpAwarded, 8)
    }

    func testFullBackupV2RoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_731_000_000)
        let fav = FavoriteItem(entryId: 1, lang: "tg", headword: "китоб", preview: "книга", addedAt: now)
        let card = FlashcardProgress(entryId: 1, lang: "tg", headword: "китоб", preview: "книга", repetitions: 2, intervalDays: 6, easeFactor: 2.5, nextReviewAt: now, masteryStage: 2, stabilityDays: 6.0, lapses: 0, lastReviewedAt: now, isKnownSkipped: false)
        let log = DailyStudyLog(dateKey: "2026-11-15", wordsReviewed: 5, wordsLearned: 2, xpEarned: 55, roundsCompleted: 1, studySeconds: 90, correctReviews: 4)
        let placement = FavoritesBackup.PlacementRecord(cefrLevel: "A2", ceilingFreq: 82, baselineWords: 500)

        let data = try FavoritesBackup.encodeFull(favorites: [fav], flashcards: [card], dailyLogs: [log], placement: placement, exportedAt: now)
        let decoded = try FavoritesBackup.decodeFull(from: data)
        XCTAssertEqual(decoded.favorites.count, 1)
        XCTAssertEqual(decoded.flashcards.count, 1)
        XCTAssertEqual(decoded.flashcards.first?.masteryStage, 2)
        XCTAssertEqual(decoded.dailyLogs.first?.studySeconds, 90)
        XCTAssertEqual(decoded.placement?.cefrLevel, "A2")
    }

    func testTransliteratorAndDetailSensesHomographsSynonyms() async throws {
        XCTAssertEqual(TajikTransliterator.toLatin("Салом"), "salom")
        XCTAssertEqual(TajikTransliterator.toLatin("соҳибӣ"), "sohibī")
        XCTAssertEqual(TajikTransliterator.toLatin("хӯрдан"), "khūrdan")
        XCTAssertEqual(TajikTransliterator.toLatin("мекунам"), "mekunam")

        let repo = try DictionaryRepository()
        let outcome = try await repo.search(query: "соҳибӣ", mode: .tjRu)
        let nounHit = try XCTUnwrap(outcome.results.first { $0.headword == "соҳибӣ" && $0.pos == .noun })
        let loadedDetail = try await repo.detail(id: nounHit.id, mode: .tjRu)
        let detail = try XCTUnwrap(loadedDetail)

        XCTAssertFalse(detail.homographs.isEmpty)
        let adjectiveTarget = try XCTUnwrap(detail.homographs.first {
            $0.headword == nounHit.headword && $0.language == nounHit.language && $0.pos == .adjective
        })
        XCTAssertNotEqual(adjectiveTarget.id, nounHit.id)
        let followedTarget = try await repo.detail(id: adjectiveTarget.id, mode: .tjRu)
        let adjective = try XCTUnwrap(followedTarget)
        XCTAssertEqual(adjective.entry.id, adjectiveTarget.id)
        XCTAssertEqual(adjective.entry.pos, .adjective)
        XCTAssertFalse(detail.synonyms.isEmpty)
        XCTAssertFalse(detail.relatedWords.isEmpty)

        let ruTranslations = detail.translations[.russian] ?? []
        XCTAssertTrue(Set(ruTranslations.map(\.position)).count >= 2)

        let blindOutcome = try await repo.search(query: "blind", mode: .tjEn)
        let blindHit = try XCTUnwrap(blindOutcome.results.first { $0.headword == "blind" })
        XCTAssertTrue(blindHit.preview.hasPrefix("кӯр"))

        let withOutcome = try await repo.search(query: "with", mode: .tjEn)
        let withHit = try XCTUnwrap(withOutcome.results.first { $0.headword == "with" })
        XCTAssertTrue(withHit.preview.hasPrefix("бо"))
    }

    func testLearnerDetailReturnsOrderedSensesScopedToEntry() async throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "dictionary", withExtension: "sqlite"))
        let repo = try DictionaryRepository(databaseURL: url)
        let oracle = try SQLiteDatabase(path: url.path)

        // Shared dictionary pin 7455d707: both fixture entries have three senses.
        let entryIDs: [Int64] = [23, 26]
        for entryID in entryIDs {
            let result = try await repo.fetchLearnerDetail(entryId: entryID, baseLang: .tajik)
            let detail = try XCTUnwrap(result)
            XCTAssertEqual(detail.entry.id, entryID)
            XCTAssertEqual(detail.senses.map(\.order), [1, 2, 3])

            let expectedIDs = try oracle.query(
                "SELECT id FROM senses WHERE entry_id = ?",
                bindings: [.int64(entryID)]
            ) { $0.int64(0) }
            XCTAssertEqual(expectedIDs.count, 3)
            XCTAssertEqual(Set(detail.senses.map(\.id)), Set(expectedIDs))
        }
    }

    func testLingvistTargetLanguageTrainerAndRussianEntryResolution() async throws {
        let repo = try DictionaryRepository()
        let domOutcome = try await repo.search(query: "дом", mode: .tjRu)
        let domHit = try XCTUnwrap(domOutcome.results.first { $0.headword.lowercased() == "дом" })
        let resolved = try await repo.learningCandidates(forEntryIds: [domHit.id], mode: .tjEn)
        let first = try XCTUnwrap(resolved.first)
        XCTAssertEqual(first.entryId, domHit.id)
        XCTAssertEqual(first.language, .tajik)
        XCTAssertEqual(first.headword, "хона")
        XCTAssertTrue(first.preview.contains("house"))

        let candidates = [
            WordCardCandidate(entryId: 1, language: .tajik, headword: "хона", preview: "house, home, room", pos: .noun, frequency: 95, topic: "home", exampleTg: "Ин хона калон аст.", examplePartner: "This house is big."),
            WordCardCandidate(entryId: 2, language: .tajik, headword: "рафтан", preview: "to go, to leave", pos: .verb, frequency: 96, topic: "verbs", exampleTg: "Ман ба мактаб меравам.", examplePartner: "I go to school."),
            WordCardCandidate(entryId: 3, language: .tajik, headword: "китоб", preview: "book", pos: .noun, frequency: 94, topic: "education", exampleTg: nil, examplePartner: nil),
            WordCardCandidate(entryId: 4, language: .tajik, headword: "об", preview: "water", pos: .noun, frequency: 98, topic: "food", exampleTg: nil, examplePartner: nil),
        ]
        let now = Date(timeIntervalSince1970: 1_731_000_000)
        let items = WordGameEngine.makeRoundItems(
            selected: Array(candidates.prefix(3)),
            allPool: candidates,
            fallbackDistractors: ["салом", "дӯст"],
            progressById: [
                2: WordProgressSnapshot(entryId: 2, masteryStage: 1, stabilityDays: 1.5, repetitions: 1, lapses: 0, lastReviewedAt: now, nextReviewAt: now.addingTimeInterval(3600)),
                3: WordProgressSnapshot(entryId: 3, masteryStage: 2, stabilityDays: 4.0, repetitions: 2, lapses: 0, lastReviewedAt: now, nextReviewAt: now.addingTimeInterval(3600))
            ]
        )
        let houseItem = items[0]
        XCTAssertEqual(houseItem.challengeKind, .typing)
        XCTAssertEqual(houseItem.targetAnswer, "house")
        XCTAssertEqual(houseItem.buildTarget, "house")
        XCTAssertTrue(houseItem.choices.contains("house"))
        XCTAssertFalse(houseItem.choices.contains("home"))
        XCTAssertEqual(houseItem.clozeSentence, "This ____ is big.")
        XCTAssertEqual(houseItem.clozeTranslation, "Ин хона калон аст.")

        let goItem = items[1]
        XCTAssertEqual(goItem.challengeKind, .typing)
        XCTAssertEqual(goItem.targetAnswer, "to go")
        XCTAssertEqual(goItem.buildTarget, "go")
        XCTAssertEqual(goItem.clozeSentence, "I ____ to school.")

        let bookItem = items[2]
        XCTAssertEqual(bookItem.challengeKind, .typing)

        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "house", target: houseItem.buildTarget, acceptedAnswers: houseItem.acceptedAnswers), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "home", target: houseItem.buildTarget, acceptedAnswers: houseItem.acceptedAnswers), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "go", target: goItem.buildTarget, acceptedAnswers: goItem.acceptedAnswers), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "to go", target: goItem.buildTarget, acceptedAnswers: goItem.acceptedAnswers), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "leave", target: goItem.buildTarget, acceptedAnswers: goItem.acceptedAnswers), .exact)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "hause", target: houseItem.buildTarget, acceptedAnswers: houseItem.acceptedAnswers), .tajikLetterNearMiss(target: "house"))
    }

    @MainActor
    func testMultiLearnerProfilesLimitAndSettingsIsolation() {
        let suiteName = "tj.tajikdictionary.tests.profiles.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertEqual(store.activeProfileId, LearnerProfile.defaultProfileId)

        // Configure Profile #1
        store.studyMode = .tjRu
        store.dailyGoal = 15
        XCTAssertFalse(store.savePractice(PracticeState(report: DiagnosticReport()), sessionID: store.practiceSessionID))

        // Add Child Profile #2 (defaults to 5 dailyGoal, 6-word round)
        let p2 = store.addProfile(name: "Zarina", avatar: "🦁", colorHex: "#1E6F9F", kind: .child)
        XCTAssertNotNil(p2)
        XCTAssertEqual(store.profiles.count, 2)
        XCTAssertEqual(store.activeProfileId, p2?.id)
        XCTAssertEqual(store.dailyGoal, 5)
        XCTAssertEqual(store.activeProfile.kind.roundSize, 6)
        XCTAssertFalse(store.hasCompletedPlacement)
        XCTAssertNil(store.placementLevel)

        // Add Adult Profile #3 (defaults to 10 dailyGoal, 10-word round)
        let p3 = store.addProfile(name: "Amir", avatar: "🚀", colorHex: "#7B1FA2", kind: .adult)
        XCTAssertNotNil(p3)
        XCTAssertEqual(store.profiles.count, 3)
        XCTAssertEqual(store.activeProfileId, p3?.id)
        XCTAssertEqual(store.dailyGoal, 10)

        // 4th profile exceeds LearnerProfile.maxProfiles (3) and must return nil
        let p4 = store.addProfile(name: "Extra", avatar: "🐼", colorHex: "#E65100", kind: .adult)
        XCTAssertNil(p4)
        XCTAssertEqual(store.profiles.count, 3)

        // Switch back to Profile #1 and verify settings isolation
        store.switchProfile(to: LearnerProfile.defaultProfileId)
        XCTAssertEqual(store.studyMode, .tjRu)
        XCTAssertEqual(store.dailyGoal, 15)
        XCTAssertNil(store.placementLevel)

        // Delete Profile #2 and #3; cannot delete last remaining profile
        XCTAssertTrue(store.deleteProfile(id: p2!.id))
        XCTAssertTrue(store.deleteProfile(id: p3!.id))
        XCTAssertEqual(store.profiles.count, 1)
        XCTAssertFalse(store.deleteProfile(id: LearnerProfile.defaultProfileId))
    }

    func testMultiProfileBackupV1RoundTrip() throws {
        let p1 = LearnerProfile.defaultProfile(name: "Parent", createdAtMs: 1_731_000_000_000)
        let p2 = LearnerProfile(id: "p_child1", name: "Zarina", avatar: "🦊", colorHex: "#E65100", kind: .child, createdAtMs: 1_731_000_100_000)
        let entries = [
            FavoritesBackup.ProfileEntryBackup(
                profile: p1,
                settings: FavoritesBackup.ProfileSettingsBackup(
                    studyMode: DictionaryMode.tjRu.rawValue,
                    dailyGoal: 15,
                    placementLevel: "A2",
                    placementCeilingFreq: 82,
                    placementBaselineWords: 500
                ),
                favorites: [
                    FavoritesBackup.Record(entryId: 42, lang: "tg", headword: "китоб", preview: "книга", addedAt: 1_731_000_000_000)
                ],
                flashcards: [
                    FavoritesBackup.FlashcardRecord(
                        entryId: 42,
                        lang: "tg",
                        headword: "китоб",
                        preview: "книга",
                        repetitions: 4,
                        intervalDays: 10,
                        easeFactor: 2.5,
                        nextReviewAt: 1_731_900_000_000,
                        masteryStage: 3,
                        stabilityDays: 10.0,
                        lapses: 0,
                        lastReviewedAt: 1_731_000_000_000,
                        isKnownSkipped: false
                    )
                ],
                dailyLogs: [
                    FavoritesBackup.DailyLogRecord(dateKey: "2026-11-22", wordsReviewed: 15, wordsLearned: 5, xpEarned: 180, roundsCompleted: 2, studySeconds: 300, correctReviews: 14)
                ]
            ),
            FavoritesBackup.ProfileEntryBackup(
                profile: p2,
                settings: FavoritesBackup.ProfileSettingsBackup(
                    studyMode: DictionaryMode.tjEn.rawValue,
                    dailyGoal: 5,
                    placementLevel: nil,
                    placementCeilingFreq: 100,
                    placementBaselineWords: 0
                ),
                favorites: [],
                flashcards: [],
                dailyLogs: [
                    FavoritesBackup.DailyLogRecord(dateKey: "2026-11-22", wordsReviewed: 6, wordsLearned: 3, xpEarned: 80, roundsCompleted: 1, studySeconds: 120, correctReviews: 6)
                ]
            ),
        ]

        let data = try FavoritesBackup.encodeProfiles(profiles: entries, activeProfileId: "p_child1")
        let decoded = try FavoritesBackup.decodeProfiles(from: data)
        XCTAssertEqual(decoded.format, FavoritesBackup.profileBackupFormat)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.activeProfileId, "p_child1")
        XCTAssertEqual(decoded.profiles.count, 2)
        XCTAssertEqual(decoded.profiles[0].profile.name, "Parent")
        XCTAssertEqual(decoded.profiles[0].settings.placementLevel, "A2")
        XCTAssertEqual(decoded.profiles[0].favorites.count, 1)
        XCTAssertEqual(decoded.profiles[0].flashcards.count, 1)
        XCTAssertEqual(decoded.profiles[1].profile.name, "Zarina")
        XCTAssertEqual(decoded.profiles[1].profile.kind, .child)
        XCTAssertEqual(decoded.profiles[1].settings.dailyGoal, 5)
    }

    func testFrequencyWordListOrderingAndDeduplication() async throws {
        let repo = try DictionaryRepository()
        let rareOrArchaic: Set<String> = ["инҷониб", "валек", "валекин", "ҳу", "бадон", "эдар", "ҳува", "маа"]

        for mode in [DictionaryMode.tjEn, .tjRu] {
            let top = try await repo.learningCandidates(topic: nil, mode: mode, limit: 40)
            XCTAssertEqual(top.count, 40)
            for item in top {
                XCTAssertFalse(rareOrArchaic.contains(item.headword), "Unexpected rare/archaic word \(item.headword) in top 40 for \(mode)")
                XCTAssertTrue(item.isPrimaryConcept)
                XCTAssertGreaterThanOrEqual(item.frequency, 70)
            }
            let ranks = top.compactMap(\.partnerRank)
            XCTAssertEqual(ranks.count, 40)
            XCTAssertEqual(Set(ranks).count, 40, "Duplicate partnerRank in top 40 for \(mode)")
            XCTAssertEqual(ranks, ranks.sorted(), "Non-monotonic partnerRank in top 40 for \(mode)")
        }
    }

    func testLearningCandidatesExcludingIdsAndStartOffset() async throws {
        let repo = try DictionaryRepository()
        let first500 = try await repo.learningCandidates(topic: nil, mode: .tjEn, limit: 500)
        XCTAssertEqual(first500.count, 500)
        let excluded = Set(first500.map(\.entryId))

        let nextBatch = try await repo.learningCandidates(topic: nil, mode: .tjEn, excludingIds: excluded, limit: 20)
        XCTAssertEqual(nextBatch.count, 20)
        XCTAssertTrue(nextBatch.allSatisfy { !excluded.contains($0.entryId) })
        XCTAssertEqual(nextBatch.first?.curriculumRank, 501)

        let offsetBatch = try await repo.learningCandidates(topic: nil, mode: .tjEn, startOffset: 150, limit: 15)
        XCTAssertEqual(offsetBatch.count, 15)
        XCTAssertEqual(offsetBatch.first?.curriculumRank, 151)
        XCTAssertFalse(offsetBatch.contains { $0.headword == "инҷониб" })
    }

    func testLearningCandidatesForEntryIdsReturnsPartnerRankAndCanonicalizes() async throws {
        let repo = try DictionaryRepository()
        let waterEn = try await repo.search(query: "water", mode: .tjEn).results.first { $0.headword == "water" }
        let waterRu = try await repo.search(query: "вода", mode: .tjRu).results.first { $0.headword == "вода" }
        let obTg = try await repo.search(query: "об", mode: .tjEn).results.first { $0.headword == "об" && $0.language == .tajik }

        let ids = [try XCTUnwrap(waterEn?.id), try XCTUnwrap(waterRu?.id), try XCTUnwrap(obTg?.id)]
        let canonical = try await repo.learningCandidates(forEntryIds: ids, mode: .tjEn, canonicalizeToTajik: true)
        XCTAssertEqual(canonical.count, 1)
        XCTAssertEqual(canonical.first?.entryId, obTg?.id)
        XCTAssertEqual(canonical.first?.headword, "об")
        XCTAssertNotNil(canonical.first?.partnerRank)
    }

    func testPlacementPoolUsesCurriculumRanks() async throws {
        let repo = try DictionaryRepository()
        let pool = try await repo.placementPool(mode: .tjEn)
        XCTAssertFalse(pool.isEmpty)
        XCTAssertTrue(pool.allSatisfy { $0.curriculumRank != nil })

        let questions = WordGameEngine.buildPlacementQuestions(pool: pool)
        XCTAssertEqual(questions.count, 12)
        XCTAssertEqual(Set(questions.map(\.tier)), Set(1...4))
    }

    func testCollocationsSecondarySchoolAndCleanMaktabkhona() async throws {
        let repo = try DictionaryRepository()
        let en = try await repo.search(query: "secondary school", mode: .tjEn)
        XCTAssertEqual(en.matchType, .direct)
        XCTAssertEqual(en.results.first?.language, .english)
        XCTAssertEqual(en.results.first?.headword, "secondary school")
        XCTAssertTrue(en.results.first?.preview.contains("мактаби миёна") == true)

        let ru = try await repo.search(query: "средняя школа", mode: .tjRu)
        XCTAssertEqual(ru.matchType, .direct)
        XCTAssertEqual(ru.results.first?.language, .russian)
        XCTAssertEqual(ru.results.first?.headword, "средняя школа")
        XCTAssertTrue(ru.results.first?.preview.contains("мактаби миёна") == true)

        let tg = try await repo.search(query: "мактаби миёна", mode: .tjEn)
        XCTAssertEqual(tg.matchType, .direct)
        XCTAssertEqual(tg.results.first?.language, .tajik)
        XCTAssertTrue(tg.results.first?.preview.contains("secondary school") == true)

        let maktabkhona = try await repo.search(query: "мактабхона", mode: .tjEn)
        XCTAssertEqual(maktabkhona.results.first?.preview, "school building")
    }

    func testCurriculumMatchesSharedGoldenOrderAndCollocationGating() async throws {
        let repo = try DictionaryRepository()
        for (mode, file) in [(DictionaryMode.tjEn, "shared/spec/learn_order_en.txt"), (DictionaryMode.tjRu, "shared/spec/learn_order_ru.txt")] {
            let text = try String(contentsOf: Self.repoRootURL.appendingPathComponent(file), encoding: .utf8)
            let expectedIds = text.split(separator: "\n").compactMap { Int64($0.split(separator: "\t").first ?? "") }
            XCTAssertEqual(expectedIds.count, 500)
            let actual = try await repo.learningCandidates(topic: nil, mode: mode, limit: 500)
            XCTAssertEqual(actual.map(\.entryId), expectedIds)
        }

        let top1000En = try await repo.learningCandidates(topic: nil, mode: .tjEn, limit: 1000)
        XCTAssertTrue(top1000En.allSatisfy { $0.frequency >= 40 })
        let top150Targets = Set(top1000En.prefix(150).map { WordGameEngine.primaryTargetWord($0.preview).lowercased() })
        for core in ["i", "you", "what", "no", "good", "house", "school", "water"] {
            XCTAssertTrue(top150Targets.contains(core), "Expected '\(core)' in top 150 EN curriculum")
        }

        // Runtime collocation gating: secondary school deferred while school or secondary is unstudied
        let school = WordCardCandidate(entryId: 1, language: .tajik, headword: "мактаб", preview: "school", pos: .noun, frequency: 98, topic: "education", exampleTg: nil, examplePartner: nil, curriculumRank: 130)
        let secondary = WordCardCandidate(entryId: 2, language: .tajik, headword: "пайрав", preview: "secondary", pos: .adjective, frequency: 75, topic: nil, exampleTg: nil, examplePartner: nil, curriculumRank: 1478)
        let secSchool = WordCardCandidate(entryId: 3, language: .tajik, headword: "мактаби миёна", preview: "secondary school", pos: .noun, frequency: 85, topic: "education", exampleTg: nil, examplePartner: nil, curriculumRank: 200)
        let book = WordCardCandidate(entryId: 4, language: .tajik, headword: "китоб", preview: "book", pos: .noun, frequency: 95, topic: "education", exampleTg: nil, examplePartner: nil, curriculumRank: 250)

        let gatedRound = WordGameEngine.buildRoundQueue(candidates: [school, secSchool, book, secondary], progressById: [:], roundSize: 2)
        XCTAssertEqual(gatedRound.map(\.entryId), [1, 4])

        let now = Date()
        let studied = WordProgressSnapshot(entryId: 1, masteryStage: 2, stabilityDays: 5, repetitions: 2, lapses: 0, lastReviewedAt: now, nextReviewAt: now.addingTimeInterval(86400))
        let studied2 = WordProgressSnapshot(entryId: 2, masteryStage: 2, stabilityDays: 5, repetitions: 2, lapses: 0, lastReviewedAt: now, nextReviewAt: now.addingTimeInterval(86400))
        let ungatedRound = WordGameEngine.buildRoundQueue(candidates: [school, secSchool, book, secondary], progressById: [1: studied, 2: studied2], roundSize: 2)
        XCTAssertEqual(ungatedRound.map(\.entryId), [3, 4])
    }

    func testLingvistClozeParsingBilingualPromptsHintsAndStarterRamp() async throws {
        // 1. Starter training ramp: 3 -> 5 -> 7 -> 10 for adults, 3 -> 4 -> 6 for children
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 0, profileKind: .adult), 3)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 1, profileKind: .adult), 5)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 2, profileKind: .adult), 7)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 3, profileKind: .adult), 10)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 5, profileKind: .adult, preferredSize: 15), 15)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 0, profileKind: .child), 3)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 1, profileKind: .child), 4)
        XCTAssertEqual(WordGameEngine.recommendedRoundSize(completedRounds: 2, profileKind: .child), 6)
        XCTAssertTrue(WordGameEngine.isStarterWarmUp(completedRounds: 0))
        XCTAssertTrue(WordGameEngine.isStarterWarmUp(completedRounds: 2))
        XCTAssertFalse(WordGameEngine.isStarterWarmUp(completedRounds: 3))

        // 2. Cloze parser & Russian highlight stripping
        let parsed = WordGameEngine.parseClozeTemplate("My son studies at {{secondary school}}.")
        XCTAssertEqual(parsed?.prefix, "My son studies at ")
        XCTAssertEqual(parsed?.target, "secondary school")
        XCTAssertEqual(parsed?.suffix, ".")
        let stripped = WordGameEngine.stripClozeMarkers("Мой сын учится в {{средней школе}}.")
        XCTAssertEqual(stripped.plain, "Мой сын учится в средней школе.")
        XCTAssertEqual(stripped.target, "средней школе")

        // 3. Bilingual TJ + RU in tjEn vs spoiler-free TJ-only in tjRu
        let collocationCard = WordCardCandidate(
            entryId: 9001,
            language: .tajik,
            headword: "мактаби миёна",
            preview: "secondary school",
            pos: .noun,
            frequency: 85,
            topic: "education",
            exampleTg: nil,
            examplePartner: nil,
            previewRu: "средняя школа",
            clozeEn: "My son studies at {{secondary school}}.",
            clozeRu: "Мой сын учится в {{средней школе}}.",
            clozeTgSentence: "Писарам дар мактаби миёна мехонад.",
            clozeHintEn: nil,
            clozeHintRu: "предл. п.",
            clozeAcceptedEn: ["high school"],
            clozeAcceptedRu: ["средняя школа"],
            clozeDifficulty: 1
        )
        let enItems = WordGameEngine.makeRoundItems(
            selected: [collocationCard],
            allPool: [collocationCard],
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .tjEn
        )
        XCTAssertEqual(enItems[0].challengeKind, .typing)
        XCTAssertTrue(enItems[0].isCollocation)
        XCTAssertEqual(enItems[0].targetAnswer, "secondary school")
        XCTAssertEqual(enItems[0].clozePrompt?.translationTg, "Писарам дар мактаби миёна мехонад.")
        XCTAssertEqual(enItems[0].clozePrompt?.translationRu, "Мой сын учится в средней школе.")
        XCTAssertEqual(enItems[0].clozePrompt?.translationRuHighlight, "средней школе")
        XCTAssertEqual(enItems[0].previewRu, "средняя школа")

        let ruItems = WordGameEngine.makeRoundItems(
            selected: [collocationCard],
            allPool: [collocationCard],
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .tjRu
        )
        XCTAssertEqual(ruItems[0].targetAnswer, "средней школе")
        XCTAssertEqual(ruItems[0].clozePrompt?.hintTag, "предл. п.")
        XCTAssertEqual(ruItems[0].clozePrompt?.translationTg, "Писарам дар мактаби миёна мехонад.")
        XCTAssertNil(ruItems[0].clozePrompt?.translationRu)
        XCTAssertNil(ruItems[0].previewRu)

        // 4. Accepted answers, Russian ё/е equivalence, progressive hints, and character diff
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "high school", target: enItems[0].buildTarget, acceptedAnswers: enItems[0].acceptedAnswers),
            .exact
        )
        XCTAssertEqual(
            WordGameEngine.checkTypedAnswer(input: "зеленый чай", target: "зелёный чай"),
            .exact
        )
        XCTAssertEqual(WordGameEngine.maxHintCount(for: "go"), 0)
        XCTAssertFalse(WordGameEngine.canUseHint(currentInput: "", target: "go", hintsUsed: 0))
        XCTAssertEqual(WordGameEngine.nextHintText(currentInput: "", target: "go", hintsUsed: 0), "")

        // Repeated hint taps on "water" cap at maxHintCount = 2 ("wa") and never spoil the full word
        XCTAssertEqual(WordGameEngine.maxHintCount(for: "water"), 2)
        var waterHint = ""
        for used in 0..<4 {
            waterHint = WordGameEngine.nextHintText(currentInput: waterHint, target: "water", hintsUsed: used)
        }
        XCTAssertEqual(waterHint, "wa")
        XCTAssertFalse(WordGameEngine.canUseHint(currentInput: waterHint, target: "water", hintsUsed: 2))

        // Repeated hint taps on "green tea" cap at maxHintCount = 3 ("gre"), and never reveal the last 2 chars
        var teaHint = ""
        for used in 0..<5 {
            teaHint = WordGameEngine.nextHintText(currentInput: teaHint, target: "green tea", hintsUsed: used)
        }
        XCTAssertEqual(teaHint, "gre")
        XCTAssertEqual(WordGameEngine.nextHintText(currentInput: "green", target: "green tea", hintsUsed: 0), "green t")
        XCTAssertFalse(WordGameEngine.canUseHint(currentInput: "green t", target: "green tea", hintsUsed: 1))
        let diff = WordGameEngine.diffCharacters(typed: "boka", correct: "book")
        XCTAssertEqual(diff.map(\.isMatch), [true, true, false, false])

        // 5. Repository returns populated cloze cards when preferCloze is enabled
        let repo = try DictionaryRepository()
        let clozePool = try await repo.learningCandidates(topic: nil, mode: .tjEn, preferCloze: true, limit: 60)
        XCTAssertTrue(clozePool.count >= 40)
        XCTAssertTrue(clozePool.prefix(20).allSatisfy(\.hasClozeCard))
        let starterRound = WordGameEngine.buildRoundQueue(
            candidates: clozePool,
            progressById: [:],
            roundSize: 3,
            preferStarterCloze: true
        )
        XCTAssertEqual(starterRound.count, 3)
        XCTAssertTrue(starterRound.allSatisfy { $0.hasClozeCard && $0.clozeDifficulty == 1 })

        // 6. Placement offset rotation keeps cloze cards ahead of non-cloze cards
        for offset in [500, 2500] {
            let offsetPool = try await repo.learningCandidates(
                topic: nil,
                mode: .tjEn,
                startOffset: offset,
                preferCloze: true,
                limit: 30
            )
            XCTAssertFalse(offsetPool.isEmpty)
            XCTAssertTrue(offsetPool.prefix(15).allSatisfy(\.hasClozeCard))
        }

        // 7. Placement pool returns cloze-backed questions across all 4 tiers & <= 2 words per blank
        for mode in [DictionaryMode.tjEn, DictionaryMode.tjRu] {
            let placementPool = try await repo.placementPool(mode: mode)
            XCTAssertTrue(placementPool.count >= 40)
            XCTAssertTrue(placementPool.allSatisfy(\.hasClozeCard))
            let questions = WordGameEngine.buildPlacementQuestions(pool: placementPool)
            XCTAssertEqual(questions.count, 12)
            XCTAssertEqual(Set(questions.map(\.tier)), Set([1, 2, 3, 4]))
            for q in questions {
                let promptData = WordGameEngine.clozePromptAndAnswers(for: q.candidate, studyMode: mode)
                XCTAssertNotNil(promptData)
                if let target = promptData?.prompt.target {
                    let wordCount = target.split(whereSeparator: \.isWhitespace).count
                    XCTAssertTrue((1...2).contains(wordCount), "Expected <= 2 words in placement blank: \(target)")
                }
            }
        }

        // 8. preferClozeCards ignores unpracticed non-cloze placement seeds when cloze cards exist
        let now = Date(timeIntervalSince1970: 1_731_000_000)
        let oldNonClozeSeed = WordCardCandidate(
            entryId: 99001,
            language: .tajik,
            headword: "намуна",
            preview: "sample",
            pos: .noun,
            frequency: 60,
            topic: nil,
            exampleTg: nil,
            examplePartner: nil
        )
        let seedSnapshot = WordProgressSnapshot(
            entryId: 99001,
            masteryStage: 0,
            stabilityDays: 0.25,
            repetitions: 0,
            lapses: 1,
            lastReviewedAt: now,
            nextReviewAt: now
        )
        let mixedQueue = WordGameEngine.buildRoundQueue(
            candidates: [oldNonClozeSeed] + Array(clozePool.prefix(15)),
            progressById: [99001: seedSnapshot],
            now: now,
            roundSize: 5,
            preferClozeCards: true
        )
        XCTAssertEqual(mixedQueue.count, 5)
        XCTAssertFalse(mixedQueue.contains { $0.entryId == 99001 })

        // 9. Settings offline word count JSON formatter hides raw JSON
        let formattedStats = DictionaryStatsFormatter.formatLines(
            from: #"{"tg": 18731, "ru": 24301, "en": 21363, "translations": 209522, "cloze_cards": 638}"#
        )
        XCTAssertNotNil(formattedStats)
        XCTAssertFalse(formattedStats?.languagesLine.contains("{") ?? true)
        XCTAssertFalse(formattedStats?.languagesLine.contains("\"") ?? true)
        XCTAssertTrue(formattedStats?.languagesLine.contains("18") ?? false)
        XCTAssertTrue(formattedStats?.extrasLine?.contains("638") ?? false)
    }

    func testWordImageCatalogAndIllustratedWordOfTheDay() async throws {
        let dir = Self.repoRootURL.appendingPathComponent("TajikDictionary/Resources/word_images")
        let manifestData = try Data(contentsOf: dir.appendingPathComponent("word_images.json"))
        let catalog = try WordImageCatalog(data: manifestData)

        XCTAssertGreaterThanOrEqual(catalog.dailyPool.count, 365)
        XCTAssertEqual(Set(catalog.dailyPool).count, catalog.dailyPool.count)
        XCTAssertEqual(catalog.imageKey(for: .tajik, headword: " Нон "), "bread_non")
        XCTAssertEqual(catalog.imageKey(for: .tajik, headword: "чой"), "tea_piyola")
        XCTAssertEqual(catalog.imageKey(for: .english, headword: "Apple"), "apple")
        XCTAssertEqual(catalog.imageKey(for: .russian, headword: "яблоко"), "apple")

        for lang in Language.allCases {
            for hw in catalog.headwords(for: lang) {
                if let key = catalog.imageKey(for: lang, headword: hw) {
                    let fileURL = dir.appendingPathComponent("\(key).webp")
                    XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "Missing \(key).webp")
                }
            }
        }

        let repo = try DictionaryRepository()
        let entry = try await repo.illustratedWordOfTheDay(imageCatalog: catalog)
        let unwrapped = try XCTUnwrap(entry)
        XCTAssertNotNil(catalog.imageKey(for: unwrapped.language, headword: unwrapped.headword))

        let cards = try await repo.illustratedCandidates(mode: .tjEn, imageCatalog: catalog, limit: 50)
        XCTAssertFalse(cards.isEmpty)
        XCTAssertTrue(cards.allSatisfy { catalog.imageKey(for: $0.language, headword: $0.headword) != nil })
    }

    func testReusedSentenceDeduplicationAndUzbekClozePrompts() {
        let sharedA = WordCardCandidate(
            entryId: 101,
            language: .uzbek,
            headword: "qoʻshni",
            preview: "neighbor",
            pos: .noun,
            frequency: 85,
            topic: "home",
            exampleTg: nil,
            examplePartner: nil,
            previewRu: "сосед",
            clozeEn: "Our {{neighbor}} fixed the broken window before the winter rain.",
            clozeRu: "Наш {{сосед}} починил сломанное окно до зимнего дождя.",
            clozeTgSentence: "Ҳамсояи мо пеш аз борони зимистон тирезаи шикастаро таъмир кард.",
            clozeDifficulty: 1,
            clozeUz: "Bizning {{qoʻshnimiz}} qishki yomgʻirdan oldin singan derazani tuzatdi."
        )
        let sharedB = WordCardCandidate(
            entryId: 102,
            language: .uzbek,
            headword: "deraza",
            preview: "window",
            pos: .noun,
            frequency: 85,
            topic: "home",
            exampleTg: nil,
            examplePartner: nil,
            previewRu: "окно",
            clozeEn: "Our neighbor fixed the broken {{window}} before the winter rain.",
            clozeRu: "Наш сосед починил сломанное {{окно}} до зимнего дождя.",
            clozeTgSentence: "Ҳамсояи мо пеш аз борони зимистон тирезаи шикастаро таъмир кард.",
            clozeDifficulty: 1,
            clozeUz: "Bizning qoʻshnimiz qishki yomgʻirdan oldin singan {{derazani}} tuzatdi."
        )
        let distinctC = WordCardCandidate(
            entryId: 103,
            language: .uzbek,
            headword: "yomgʻir",
            preview: "rain",
            pos: .noun,
            frequency: 80,
            topic: "weather",
            exampleTg: nil,
            examplePartner: nil,
            previewRu: "дождь",
            clozeEn: "Sudden cold {{rain}} flooded the narrow mountain road.",
            clozeRu: "Внезапный холодный {{дождь}} затопил узкую горную дорогу.",
            clozeTgSentence: "Борони сарди ногаҳонӣ роҳи танги кӯҳиро пур аз об кард.",
            clozeDifficulty: 1,
            clozeUz: "Kutilmagan sovuq {{yomgʻir}} tor togʻ yoʻlini suvga toʻldirdi."
        )

        let picked = WordGameEngine.buildRoundQueue(
            candidates: [sharedA, sharedB, distinctC],
            progressById: [:],
            roundSize: 2,
            preferClozeCards: true
        )
        XCTAssertEqual(picked.map(\.entryId), [101, 103])

        let uzEnItems = WordGameEngine.makeRoundItems(
            selected: [sharedA],
            allPool: [sharedA, distinctC],
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .uzEn
        )
        XCTAssertEqual(uzEnItems.first?.targetAnswer, "neighbor")
        XCTAssertEqual(uzEnItems.first?.clozePrompt?.translationUz, "Bizning qoʻshnimiz qishki yomgʻirdan oldin singan derazani tuzatdi.")
        XCTAssertEqual(uzEnItems.first?.clozePrompt?.translationRu, "Наш сосед починил сломанное окно до зимнего дождя.")
        XCTAssertEqual(uzEnItems.first?.clozePrompt?.translationRuHighlight, "сосед")

        let uzRuItems = WordGameEngine.makeRoundItems(
            selected: [sharedA],
            allPool: [sharedA, distinctC],
            fallbackDistractors: [],
            progressById: [:],
            studyMode: .uzRu
        )
        XCTAssertEqual(uzRuItems.first?.targetAnswer, "сосед")
        XCTAssertEqual(uzRuItems.first?.clozePrompt?.translationUz, "Bizning qoʻshnimiz qishki yomgʻirdan oldin singan derazani tuzatdi.")
        XCTAssertNil(uzRuItems.first?.clozePrompt?.translationRu)
        XCTAssertNil(uzRuItems.first?.previewRu)
    }
}
