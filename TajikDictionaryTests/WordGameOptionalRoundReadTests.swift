import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class WordGameOptionalRoundReadTests: XCTestCase {
    func testOptionalReadKeepsSuccessfulValue() async throws {
        let result = try await optionalWordGameRoundRead(or: [1]) { [2, 3] }
        XCTAssertEqual(result, [2, 3])
    }

    func testMissingDistractorsKeepOriginalPoolFallback() async throws {
        let result: [String] = try await optionalWordGameRoundRead(or: []) {
            throw NSError(domain: "SyntheticRoundRead", code: 1)
        }
        XCTAssertTrue(result.isEmpty)
    }

    func testSmartMixDistinguishesReadFailureFromRealEmpty() async throws {
        let fallback: [Int]? = nil
        let failure = try await optionalWordGameRoundRead(or: fallback) {
            throw NSError(domain: "SyntheticRoundRead", code: 1)
        }
        let empty = try await optionalWordGameRoundRead(or: fallback) { [] }
        XCTAssertNil(failure)
        XCTAssertEqual(empty, [])
    }

    func testCancellationOfOptionalLoadDoesNotFabricateFallback() async {
        do {
            _ = try await optionalWordGameRoundRead(or: [1]) { throw CancellationError() }
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOwnerReceiptRejectsProfileIncarnationRoleAndActivationChanges() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let otherSettings = NSObject(), otherContext = NSObject(), otherContainer = NSObject()
        let activation = UUID()
        func owner(profile: String = "fixture-a", creation: Int64 = 1, kind: ProfileKind = .adult,
                   epoch: UUID? = nil, settingsObject: NSObject? = nil,
                   contextObject: NSObject? = nil, containerObject: NSObject? = nil) -> WordGameMountedOwner {
            .init(settingsID: ObjectIdentifier(settingsObject ?? settings), profileID: profile,
                  createdAtMs: creation, kind: kind, activation: epoch ?? activation,
                  contextID: ObjectIdentifier(contextObject ?? context),
                  containerID: ObjectIdentifier(containerObject ?? container))
        }
        let baseline = owner()
        XCTAssertEqual(owner(), baseline)
        XCTAssertNotEqual(owner(profile: "fixture-b"), baseline)
        XCTAssertNotEqual(owner(creation: 2), baseline)
        XCTAssertNotEqual(owner(kind: .child), baseline)
        XCTAssertNotEqual(owner(epoch: UUID()), baseline)
        XCTAssertNotEqual(owner(settingsObject: otherSettings), baseline)
        XCTAssertNotEqual(owner(contextObject: otherContext), baseline)
        XCTAssertNotEqual(owner(containerObject: otherContainer), baseline)
    }

    func testRoundOwnerDistinguishesAwayAndBackModeWithNewSession() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let mount = WordGameMountedOwner(
            settingsID: ObjectIdentifier(settings), profileID: "fixture-a", createdAtMs: 1,
            kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container)
        )
        let firstSession = UUID()
        let first = WordGameRoundOwner(mount: mount, learner: .init(
            profileID: mount.profileID, practiceSessionID: firstSession, studyMode: .tjEn
        ))
        let same = WordGameRoundOwner(mount: mount, learner: .init(
            profileID: mount.profileID, practiceSessionID: firstSession, studyMode: .tjEn
        ))
        let away = WordGameRoundOwner(mount: mount, learner: .init(
            profileID: mount.profileID, practiceSessionID: UUID(), studyMode: .tjRu
        ))
        let back = WordGameRoundOwner(mount: mount, learner: .init(
            profileID: mount.profileID, practiceSessionID: UUID(), studyMode: .tjEn
        ))
        XCTAssertEqual(first, same)
        XCTAssertNotEqual(first, away)
        XCTAssertNotEqual(first, back)
    }

    func testLocalOnlyPracticeCannotReplayOrAdvanceWithStaleRouteAndNeverWritesLedger() throws {
        let container = try ModelContainer(for: FlashcardProgress.self, DailyStudyLog.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        context.insert(FlashcardProgress(entryId: 9, lang: "tg", headword: "китоб", preview: "book",
                                         repetitions: 3))
        let prior = DailyStudyLog(dateKey: "2026-12-24")
        prior.wordsReviewed = 4
        prior.wordsLearned = 2
        prior.xpEarned = 16
        context.insert(prior)
        try context.save()
        let card = WordCardCandidate(entryId: 9, language: .tajik, headword: "китоб",
            preview: "book", pos: .noun, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        let item = GameRoundItem(card: card, challengeKind: .typing, choices: [], tiles: [],
            clozeSentence: nil, isNewWord: false, targetAnswer: "book", buildTarget: "book",
            acceptedAnswers: ["book"])
        var practice = WordGameLocalPracticeState(items: [item, item])
        let first = try XCTUnwrap(practice.step)
        XCTAssertFalse(practice.answer("book", step: first, authorized: false))
        XCTAssertFalse(practice.advance(step: first, authorized: true))
        XCTAssertTrue(practice.answer("book", step: first, authorized: true))
        XCTAssertEqual(practice.feedback, .correct)
        XCTAssertFalse(practice.answer("book", step: first, authorized: true))
        XCTAssertTrue(practice.advance(step: first, authorized: true))
        let second = try XCTUnwrap(practice.step)
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(practice.reveal(step: first, authorized: true))
        XCTAssertTrue(practice.reveal(step: second, authorized: true))
        XCTAssertEqual(practice.feedback, .revealed)
        XCTAssertTrue(practice.advance(step: second, authorized: true))
        XCTAssertNil(practice.current)
        XCTAssertNil(practice.step)
        XCTAssertFalse(practice.advance(step: second, authorized: true))
        var retired = WordGameLocalPracticeState(items: [item])
        let blocked = try XCTUnwrap(retired.step)
        retired.retire()
        XCTAssertFalse(retired.answer("book", step: blocked, authorized: true))
        let read = ModelContext(container)
        XCTAssertEqual(try read.fetch(FetchDescriptor<FlashcardProgress>()).first?.repetitions, 3)
        let unchanged = try XCTUnwrap(read.fetch(FetchDescriptor<DailyStudyLog>()).first)
        XCTAssertEqual(unchanged.wordsReviewed, 4)
        XCTAssertEqual(unchanged.wordsLearned, 2)
        XCTAssertEqual(unchanged.xpEarned, 16)
        XCTAssertEqual(unchanged.roundsCompleted, 0)
    }

    func testSnapshotUsesOnlyCapturedRowsAndRejectsDuplicateProgress() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let known = WordProgressSnapshot(entryId: 1, stabilityDays: 5, nextReviewAt: now, isKnownSkipped: true)
        let weak = WordProgressSnapshot(entryId: 2, masteryStage: 1, stabilityDays: 1,
                                        lastReviewedAt: now, nextReviewAt: now)
        let stable = WordProgressSnapshot(entryId: 3, masteryStage: 3, stabilityDays: 5,
                                          lastReviewedAt: now, nextReviewAt: now)
        let untouched = WordProgressSnapshot(entryId: 4, masteryStage: 0, stabilityDays: 0, nextReviewAt: now)
        let favorites = [4, 2].map { SavedPracticeSource(entryID: Int64($0), lang: "tg", headword: "word", preview: "meaning") }
        let identities = [known, weak, stable, untouched].map {
            WordGameStoredProgressIdentity(entryID: $0.entryId, lang: "tg", headword: "word",
                                           preview: "meaning", suspended: false)
        }
        let snapshot = try WordGameRoundReadSnapshot(progress: [known, weak, stable, untouched],
                                                     storageIdentities: identities, favorites: favorites, completedRounds: 3, startOffset: 7)
        XCTAssertEqual(Set(snapshot.progressByID.keys), Set([1, 2, 3, 4]))
        XCTAssertEqual(snapshot.studiedOrSkippedIDs, Set([1, 2, 3]))
        XCTAssertEqual(snapshot.activeIDs, [2, 3])
        XCTAssertEqual(snapshot.weakIDs, [2, 4])
        XCTAssertEqual(snapshot.favorites, favorites)
        XCTAssertEqual(snapshot.completedRounds, 3)
        XCTAssertEqual(snapshot.startOffset, 7)
        XCTAssertThrowsError(try WordGameRoundReadSnapshot(progress: [known, known],
                                                            storageIdentities: [identities[0], identities[0]],
                                                            favorites: [], completedRounds: 0, startOffset: 0))
        XCTAssertThrowsError(try WordGameRoundReadSnapshot(progress: [known], storageIdentities: [],
                                                            favorites: [], completedRounds: 0, startOffset: 0))
        XCTAssertThrowsError(try WordGameRoundReadSnapshot(progress: [], storageIdentities: [identities[0]],
                                                            favorites: [], completedRounds: 0, startOffset: 0))
    }

    func testSnapshotExcludesSuspendedAndFiltersBaseLanguageAndExplainsRejection() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let activeTg = WordProgressSnapshot(entryId: 10, masteryStage: 1, stabilityDays: 1,
                                            lastReviewedAt: now, nextReviewAt: now)
        let suspendedTg = WordProgressSnapshot(entryId: 11, masteryStage: 1, stabilityDays: 1,
                                               lastReviewedAt: now, nextReviewAt: now)
        let activeRu = WordProgressSnapshot(entryId: 12, masteryStage: 1, stabilityDays: 1,
                                            lastReviewedAt: now, nextReviewAt: now)
        let ids = [
            WordGameStoredProgressIdentity(entryID: 10, lang: "tg", headword: "китоб", preview: "book", suspended: false),
            WordGameStoredProgressIdentity(entryID: 11, lang: "tg", headword: "қалам", preview: "pen", suspended: true),
            WordGameStoredProgressIdentity(entryID: 12, lang: "ru", headword: "дом", preview: "house", suspended: false),
        ]
        let favorites = [
            SavedPracticeSource(entryID: 13, lang: "tg", headword: "об", preview: "water")
        ]
        let snapshot = try WordGameRoundReadSnapshot(
            progress: [activeTg, suspendedTg, activeRu],
            storageIdentities: ids,
            favorites: favorites,
            completedRounds: 1,
            startOffset: 0
        )
        XCTAssertEqual(snapshot.studiedOrSkippedIDs, Set([10, 11, 12]))
        XCTAssertEqual(snapshot.activeIDs, [10, 12])
        XCTAssertEqual(snapshot.weakIDs, [10, 12])
        XCTAssertEqual(snapshot.activeIDs(forBaseLanguage: .tajik), [10])
        XCTAssertEqual(snapshot.weakIDs(forBaseLanguage: .tajik), [10])
        XCTAssertEqual(snapshot.activeIDs(forBaseLanguage: .russian), [12])

        func candidate(_ id: Int64, lang: Language = .tajik, headword: String, preview: String) -> WordCardCandidate {
            WordCardCandidate(entryId: id, language: lang, headword: headword, preview: preview,
                              pos: .noun, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil)
        }
        let normal = WordGameStorageRequirements(existing: false, favorite: false)
        let existingReq = WordGameStorageRequirements(existing: true, favorite: false)
        let favReq = WordGameStorageRequirements(existing: false, favorite: true)

        XCTAssertNil(snapshot.storageRejectionReason(for: candidate(10, headword: "китоб", preview: "book"), requirements: normal))
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(10, headword: "китоб", preview: "книга"), requirements: normal), .previewMismatch)
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(10, headword: "китобы", preview: "book"), requirements: normal), .headwordMismatch)
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(10, lang: .russian, headword: "китоб", preview: "book"), requirements: normal), .langMismatch)
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(11, headword: "қалам", preview: "pen"), requirements: normal), .suspended)
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(99, headword: "нав", preview: "new"), requirements: existingReq), .missingExisting)
        XCTAssertEqual(snapshot.storageRejectionReason(for: candidate(13, headword: "об", preview: "вода"), requirements: favReq), .favoriteMismatch)
    }

    func testUnregisteredContainerCannotMintOwnerOrOpenAStore() throws {
        let suite = "WordGameOwnerFixture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FlashcardProgress.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let profileID = settings.activeProfileId
        let origin = SavedWordProfileOrigin(profileID: profileID, activation: settings.savedWordActivation,
                                           containerID: ObjectIdentifier(container))
        XCTAssertNil(settings.registeredModelContainerID(for: profileID))
        XCTAssertNil(WordGameMountedOwner.capture(settings: settings, context: context, origin: nil))
        XCTAssertNil(WordGameMountedOwner.capture(settings: settings, context: context, origin: origin))
        XCTAssertNil(settings.registeredModelContainerID(for: profileID))
        XCTAssertFalse(context.hasChanges)
    }
}
