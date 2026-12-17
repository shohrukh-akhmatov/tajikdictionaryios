import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class SavedWordSafetyTests: XCTestCase {
    private static func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "tj.tajikdictionary.tests.savedsafety.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    @MainActor
    func testReusedNumericEntryIDShowsUnresolvedSnapshotWithoutOpeningReusedRowOrMutatingState() throws {
        let schema = Schema([FavoriteItem.self, FlashcardProgress.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext

        let (defaults, suiteName) = try Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = SettingsStore(defaults: defaults)

        let dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let favorite = FavoriteItem(entryId: 41, lang: "en", headword: "talven", preview: "a lens")
        let progress = FlashcardProgress(
            entryId: 41,
            lang: "en",
            headword: "talven",
            preview: "a lens",
            repetitions: 5,
            intervalDays: 14,
            nextReviewAt: dueDate,
            masteryStage: 3,
            lapses: 1
        )
        context.insert(favorite)
        context.insert(progress)
        try context.save()

        let candidatesForward = [
            SavedWordCandidate(entryID: 41, lang: "en", headword: "talven", preview: "a fastener"),
            SavedWordCandidate(entryID: 42, lang: "en", headword: "talven", preview: "a lens"),
        ]
        let candidatesReversed = Array(candidatesForward.reversed())

        let review = SavedWordReviewSummary(
            repetitions: progress.repetitions,
            intervalDays: progress.intervalDays,
            nextReviewAt: progress.nextReviewAt,
            masteryStage: progress.masteryStage,
            lapses: progress.lapses,
            isKnownSkipped: progress.isKnownSkipped
        )
        let input = SavedWordSnapshotInput(
            entryID: favorite.entryId,
            lang: favorite.lang,
            headword: favorite.headword,
            preview: favorite.preview,
            reviewSummary: review
        )

        let token = settings.currentActivationToken
        for candidates in [candidatesForward, candidatesReversed] {
            let decision = SavedWordIdentityGuard.evaluateTap(
                saved: input,
                candidates: candidates,
                capturedToken: token,
                currentToken: settings.currentActivationToken
            )
            guard case .showUnresolvedSnapshot(let snapshot) = decision else {
                XCTFail("Expected unresolved snapshot for reused numeric entry ID, got \(decision)")
                return
            }
            XCTAssertEqual(snapshot.entryID, 41)
            XCTAssertEqual(snapshot.headword, "talven")
            XCTAssertEqual(snapshot.savedMeaning, "a lens")
            XCTAssertEqual(snapshot.reason, .senseMismatch)
            XCTAssertEqual(snapshot.reviewSummary, review)
        }

        // Verify persisted SwiftData rows were never rewritten, merged, or deleted.
        let favsAfter = try context.fetch(FetchDescriptor<FavoriteItem>())
        let cardsAfter = try context.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(favsAfter.count, 1)
        XCTAssertEqual(favsAfter.first?.entryId, 41)
        XCTAssertEqual(favsAfter.first?.headword, "talven")
        XCTAssertEqual(favsAfter.first?.preview, "a lens")
        XCTAssertEqual(cardsAfter.count, 1)
        XCTAssertEqual(cardsAfter.first?.entryId, 41)
        XCTAssertEqual(cardsAfter.first?.repetitions, 5)
        XCTAssertEqual(cardsAfter.first?.intervalDays, 14)
        XCTAssertEqual(cardsAfter.first?.nextReviewAt, dueDate)
    }

    @MainActor
    func testAmbiguousHomographCollisionReturnsUnresolvedWithoutSilentMerge() throws {
        let schema = Schema([FavoriteItem.self, FlashcardProgress.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        let context = container.mainContext

        let favorite = FavoriteItem(entryId: 51, lang: "en", headword: "mirest", preview: "a mount")
        let progress = FlashcardProgress(
            entryId: 51,
            lang: "en",
            headword: "mirest",
            preview: "a mount",
            repetitions: 2,
            intervalDays: 4,
            masteryStage: 1
        )
        context.insert(favorite)
        context.insert(progress)
        try context.save()

        let input = SavedWordSnapshotInput(
            entryID: favorite.entryId,
            lang: favorite.lang,
            headword: favorite.headword,
            preview: favorite.preview,
            reviewSummary: SavedWordReviewSummary(
                repetitions: progress.repetitions,
                intervalDays: progress.intervalDays,
                nextReviewAt: progress.nextReviewAt,
                masteryStage: progress.masteryStage
            )
        )

        let tiedCandidates = [
            SavedWordCandidate(entryID: 51, lang: "en", headword: "mirest", preview: "a mount"),
            SavedWordCandidate(entryID: 52, lang: "en", headword: "mirest", preview: "a mount"),
        ]

        for candidates in [tiedCandidates, Array(tiedCandidates.reversed())] {
            let resolution = SavedWordIdentityGuard.resolve(saved: input, candidates: candidates)
            guard case .unresolvedSnapshot(let snapshot) = resolution else {
                XCTFail("Expected ambiguous homograph to remain unresolved, got \(resolution)")
                return
            }
            XCTAssertEqual(snapshot.reason, .ambiguousHomograph)
            XCTAssertEqual(snapshot.headword, "mirest")
            XCTAssertEqual(snapshot.savedMeaning, "a mount")
            XCTAssertEqual(snapshot.reviewSummary?.repetitions, 2)
        }

        // Distinct senses disambiguate cleanly without false blocking.
        let disambiguatedCandidates = [
            SavedWordCandidate(entryID: 51, lang: "en", headword: "mirest", preview: "a mount"),
            SavedWordCandidate(entryID: 52, lang: "en", headword: "mirest", preview: "a valley"),
        ]
        XCTAssertEqual(
            SavedWordIdentityGuard.resolve(saved: input, candidates: disambiguatedCandidates),
            .verified(entryID: 51)
        )

        // No silent merge or duplicate deletion occurred in SwiftData.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FlashcardProgress>()), 1)
    }

    @MainActor
    func testRestartPersistencePreservesSnapshotAndReviewProgressAcrossReopen() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SavedWordSafetyRestart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeURL = tempDir.appendingPathComponent("user.store")
        let (defaults, suiteName) = try Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dueDate = Date(timeIntervalSince1970: 1_810_000_000)
        let schema = Schema([FavoriteItem.self, FlashcardProgress.self])

        let firstStoreID: String
        do {
            let store = SettingsStore(defaults: defaults)
            firstStoreID = store.storeInstanceID
            let config = ModelConfiguration(schema: schema, url: storeURL)
            let container = try ModelContainer(for: schema, configurations: [config])
            let ctx = container.mainContext

            ctx.insert(FavoriteItem(entryId: 61, lang: "tg", headword: "дафтар", preview: "тетрадь"))
            ctx.insert(FlashcardProgress(
                entryId: 61,
                lang: "tg",
                headword: "дафтар",
                preview: "тетрадь",
                repetitions: 7,
                intervalDays: 21,
                nextReviewAt: dueDate,
                masteryStage: 3,
                lapses: 0
            ))
            try ctx.save()
        }

        // Simulate app restart with fresh SettingsStore and reopened SwiftData store.
        let restartedStore = SettingsStore(defaults: defaults)
        XCTAssertNotEqual(restartedStore.storeInstanceID, firstStoreID)
        XCTAssertEqual(restartedStore.profileActivationGeneration, 1)

        let config = ModelConfiguration(schema: schema, url: storeURL)
        let reopenedContainer = try ModelContainer(for: schema, configurations: [config])
        let reopenedCtx = reopenedContainer.mainContext

        let favorites = try reopenedCtx.fetch(FetchDescriptor<FavoriteItem>())
        let cards = try reopenedCtx.fetch(FetchDescriptor<FlashcardProgress>())
        XCTAssertEqual(favorites.count, 1)
        XCTAssertEqual(cards.count, 1)

        let fav = try XCTUnwrap(favorites.first)
        let card = try XCTUnwrap(cards.first)
        let input = SavedWordSnapshotInput(
            entryID: fav.entryId,
            lang: fav.lang,
            headword: fav.headword,
            preview: fav.preview,
            reviewSummary: SavedWordReviewSummary(
                repetitions: card.repetitions,
                intervalDays: card.intervalDays,
                nextReviewAt: card.nextReviewAt,
                masteryStage: card.masteryStage,
                lapses: card.lapses,
                isKnownSkipped: card.isKnownSkipped
            )
        )

        let decision = SavedWordIdentityGuard.evaluateTap(
            saved: input,
            candidates: [SavedWordCandidate(entryID: 61, lang: "tg", headword: "дафтар", preview: "книга")],
            capturedToken: restartedStore.currentActivationToken,
            currentToken: restartedStore.currentActivationToken
        )

        guard case .showUnresolvedSnapshot(let snapshot) = decision else {
            XCTFail("Expected unresolved snapshot after restart with changed sense, got \(decision)")
            return
        }
        XCTAssertEqual(snapshot.headword, "дафтар")
        XCTAssertEqual(snapshot.savedMeaning, "тетрадь")
        XCTAssertEqual(snapshot.reviewSummary?.repetitions, 7)
        XCTAssertEqual(snapshot.reviewSummary?.intervalDays, 21)
        XCTAssertEqual(snapshot.reviewSummary?.nextReviewAt, dueDate)
        XCTAssertEqual(snapshot.reviewSummary?.masteryStage, 3)
    }

    @MainActor
    func testStaleTapAfterABASwitchAndAllProfileMutationsIncrementGeneration() async throws {
        let (defaults, suiteName) = try Self.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        let tokenA1 = store.currentActivationToken
        XCTAssertEqual(tokenA1.profileID, LearnerProfile.defaultProfileId)
        XCTAssertEqual(tokenA1.generation, 1)
        XCTAssertTrue(store.isTokenLive(tokenA1))

        // 1. Create & switch A -> B
        let profileB = try XCTUnwrap(store.addProfile(name: "Child", avatar: "🦁", colorHex: "#1E6F9F", kind: .adult))
        XCTAssertGreaterThan(store.profileActivationGeneration, tokenA1.generation)
        XCTAssertFalse(store.isTokenLive(tokenA1))

        // 2. Switch back B -> A
        let genAtB = store.profileActivationGeneration
        store.switchProfile(to: LearnerProfile.defaultProfileId)
        XCTAssertEqual(store.activeProfileId, LearnerProfile.defaultProfileId)
        XCTAssertGreaterThan(store.profileActivationGeneration, genAtB)
        XCTAssertFalse(store.isTokenLive(tokenA1))

        // Even with exact matching dictionary candidate, stale A-token must be rejected.
        let matchingInput = SavedWordSnapshotInput(entryID: 10, lang: "tg", headword: "китоб", preview: "книга")
        let matchingCandidates = [SavedWordCandidate(entryID: 10, lang: "tg", headword: "китоб", preview: "книга")]
        let staleDecision = SavedWordIdentityGuard.evaluateTap(
            saved: matchingInput,
            candidates: matchingCandidates,
            capturedToken: tokenA1,
            currentToken: store.currentActivationToken
        )
        XCTAssertEqual(staleDecision, .rejectedStaleProfile)

        // Fresh token on A succeeds.
        let freshTokenA = store.currentActivationToken
        XCTAssertEqual(
            SavedWordIdentityGuard.evaluateTap(
                saved: matchingInput,
                candidates: matchingCandidates,
                capturedToken: freshTokenA,
                currentToken: store.currentActivationToken
            ),
            .openVerified(entryID: 10)
        )

        // 3. Create without switching increments generation
        let genBeforeAddNoSwitch = store.profileActivationGeneration
        let profileC = try XCTUnwrap(store.addProfile(name: "Guest", avatar: "🐼", colorHex: "#E65100", kind: .adult, switchToNew: false))
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeAddNoSwitch)

        // 4. In-place child-mode & eligibility updates increment generation
        let genBeforeChildEdit = store.profileActivationGeneration
        store.updateProfile(id: LearnerProfile.defaultProfileId, name: "Me", avatar: "🦊", colorHex: "#087653", kind: .child)
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeChildEdit)

        let genBeforeEligibility = store.profileActivationGeneration
        store.plusActive = true
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeEligibility)

        // 5. Import / restore increments generation
        let genBeforeImport = store.profileActivationGeneration
        _ = store.upsertImportedProfile(
            LearnerProfile(id: profileB.id, name: "Child Updated", avatar: "🦁", colorHex: "#1E6F9F", kind: .child),
            settingsBackup: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue, dailyGoal: 5),
            makeActive: false
        )
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeImport)

        let backupData = try FavoritesBackup.encodeProfiles(
            profiles: [
                FavoritesBackup.ProfileEntryBackup(
                    profile: profileB,
                    settings: FavoritesBackup.ProfileSettingsBackup(studyMode: DictionaryMode.tjEn.rawValue, dailyGoal: 5),
                    favorites: [],
                    flashcards: [],
                    dailyLogs: []
                )
            ],
            activeProfileId: profileB.id
        )
        let genBeforeBackupImport = store.profileActivationGeneration
        _ = try await store.importProfilesBackup(from: backupData) { id, _, _, _ in id }
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeBackupImport)

        // 6. Delete profiles increments generation and cleans up test stores
        let genBeforeDelete = store.profileActivationGeneration
        XCTAssertTrue(store.deleteProfile(id: profileC.id))
        XCTAssertGreaterThan(store.profileActivationGeneration, genBeforeDelete)
        XCTAssertTrue(store.deleteProfile(id: profileB.id))
    }

    func testRepositorySavedWordCandidatesDisambiguatesRealHomograph() async throws {
        let repo = try DictionaryRepository()
        let outcome = try await repo.search(query: "соҳибӣ", mode: .tjRu)
        let nounHit = try XCTUnwrap(outcome.results.first { $0.headword == "соҳибӣ" && $0.pos == .noun })

        let candidates = try await repo.savedWordCandidates(
            entryID: nounHit.id,
            lang: nounHit.language.rawValue,
            headword: nounHit.headword,
            mode: .tjRu
        )
        XCTAssertGreaterThan(candidates.count, 1)

        let input = SavedWordSnapshotInput(
            entryID: nounHit.id,
            lang: nounHit.language.rawValue,
            headword: nounHit.headword,
            preview: nounHit.preview
        )
        XCTAssertEqual(
            SavedWordIdentityGuard.resolve(saved: input, candidates: candidates),
            .verified(entryID: nounHit.id)
        )
    }
}
