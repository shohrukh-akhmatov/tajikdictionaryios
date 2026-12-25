import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class WordGameLaunchReceiptTests: XCTestCase {
    // Exact production matching boundary; no live store, mounted route or device
    // claim. Object identities are held alive for the full fixture.
    func testFrozenPayloadAndMissingOrChangedAuthority() throws {
        let suite = "WordGameLaunch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let context = NSObject()
        let store = NSObject()
        let otherContext = NSObject()
        let otherStore = NSObject()
        let otherSettings = NSObject()
        let activation = UUID()
        let session = UUID()
        let profile = settings.activeProfile
        func owner(settingsID: ObjectIdentifier? = nil,
                   profileID: String? = nil, createdAt: Int64? = nil,
                   activationID: UUID? = nil, contextID: ObjectIdentifier? = nil,
                   containerID: ObjectIdentifier? = nil) -> WordGameMountedOwner {
            .init(settingsID: settingsID ?? ObjectIdentifier(settings), profileID: profileID ?? profile.id,
                  createdAtMs: createdAt ?? profile.createdAtMs, kind: profile.kind,
                  activation: activationID ?? activation, contextID: contextID ?? ObjectIdentifier(context),
                  containerID: containerID ?? ObjectIdentifier(store))
        }
        let captured = WordGameLaunchOrigin(owner: owner(), practiceSessionID: session, mode: .tjEn)
        var mutableIDs: [Int64] = [11, 12]
        let receipt = captured.receipt(source: .saved, roundSize: 2, isStarterRound: true, priorityCardIds: mutableIDs)
        mutableIDs.append(99)
        XCTAssertEqual(receipt.priorityCardIds, [11, 12])
        XCTAssertEqual(receipt.source, .saved)
        XCTAssertEqual(receipt.roundSize, 2)
        XCTAssertTrue(receipt.isStarterRound)
        XCTAssertNotEqual(receipt.id, captured.receipt(source: .saved).id)
        XCTAssertTrue(captured.matches(captured))
        XCTAssertFalse(captured.matches(nil))
        for changedOwner in [owner(settingsID: ObjectIdentifier(otherSettings)), owner(profileID: "other"),
                             owner(createdAt: profile.createdAtMs + 1), owner(activationID: UUID()),
                             owner(contextID: ObjectIdentifier(otherContext)), owner(containerID: ObjectIdentifier(otherStore))] {
            XCTAssertFalse(captured.matches(.init(owner: changedOwner, practiceSessionID: session, mode: .tjEn)))
        }
        // The final mode is identical after ABA but the session is not.
        XCTAssertFalse(captured.matches(.init(owner: owner(), practiceSessionID: UUID(), mode: .tjEn)))
        XCTAssertFalse(captured.matches(.init(owner: owner(), practiceSessionID: session, mode: .tjRu)))
    }

    func testCaptureCannotOpenUnregisteredStore() throws {
        let suite = "WordGameLaunch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        let settings = SettingsStore(defaults: defaults)
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let profileID = settings.activeProfileId
        let origin = SavedWordProfileOrigin(profileID: profileID, activation: settings.savedWordActivation,
                                            containerID: ObjectIdentifier(container))
        XCTAssertNil(settings.registeredModelContainerID(for: profileID))
        XCTAssertNil(WordGameLaunchOrigin.capture(settings: settings, context: context, origin: origin))
        XCTAssertNil(WordGameLaunchOrigin.capture(settings: settings, context: context, origin: nil))
        XCTAssertNil(settings.registeredModelContainerID(for: profileID))
    }

    func testSprinterPlanRecordRequiresExactProfileIncarnationAndRetainsClearGeneration() throws {
        typealias Plan = SettingsStore.SprinterPlan
        typealias Record = SettingsStore.SprinterPlanRecord
        typealias Preimage = SettingsStore.SprinterPlanPreimage
        let owner = "fixture"
        let created: Int64 = 42
        let plan = try XCTUnwrap(Plan.make(mode: .tjEn, duration: 14, today: 20_000))
        let raw = try JSONEncoder().encode(Record(profileID: owner, createdAtMs: created, revision: UUID(), plan: plan))
        let admitted = try XCTUnwrap(Preimage.capture(rawObject: raw, profileID: owner, createdAtMs: created))
        XCTAssertEqual(admitted.plan, plan)
        XCTAssertNil(Preimage.capture(rawObject: raw, profileID: "other", createdAtMs: created))
        XCTAssertNil(Preimage.capture(rawObject: raw, profileID: owner, createdAtMs: created + 1))
        XCTAssertNil(Preimage.capture(rawObject: "unresolved", profileID: owner, createdAtMs: created))
        XCTAssertNil(Preimage.capture(rawObject: Data(repeating: 0, count: 4097), profileID: owner, createdAtMs: created))
        let absent = try XCTUnwrap(Preimage.capture(rawObject: nil, profileID: owner, createdAtMs: created))
        let clearedRaw = try JSONEncoder().encode(Record(profileID: owner, createdAtMs: created, revision: UUID(), plan: nil))
        let cleared = try XCTUnwrap(Preimage.capture(rawObject: clearedRaw, profileID: owner, createdAtMs: created))
        XCTAssertNil(cleared.plan)
        XCTAssertNotEqual(absent, cleared)
        let replacement = try JSONEncoder().encode(Record(profileID: owner, createdAtMs: created, revision: UUID(), plan: plan))
        XCTAssertNotEqual(admitted, Preimage.capture(rawObject: replacement, profileID: owner, createdAtMs: created))
        XCTAssertNotEqual(SettingsStore.sprinterStorageKey(profileID: owner, createdAtMs: created),
                          SettingsStore.sprinterStorageKey(profileID: owner, createdAtMs: created + 1))
    }

    func testLearnOptionsVisitRetiresSynchronouslyAcrossEffectiveAwayAndBack() throws {
        let original = UUID()
        XCTAssertEqual(LearnOptionsVisitFence.afterToggle(current: true, requested: true, visit: original), original)
        let away = try XCTUnwrap(LearnOptionsVisitFence.afterToggle(current: true, requested: false, visit: original))
        let back = try XCTUnwrap(LearnOptionsVisitFence.afterToggle(current: false, requested: true, visit: away))
        XCTAssertNotEqual(original, away)
        XCTAssertNotEqual(original, back)
        XCTAssertNotEqual(away, back)
        XCTAssertNil(LearnOptionsVisitFence.afterToggle(current: false, requested: true, visit: nil))
    }

    func testSprinterDateAdmissionUsesLanguageAndNeverReportsExpiredAsFuture() throws {
        typealias Plan = SettingsStore.SprinterPlan
        let english = try XCTUnwrap(Plan.make(mode: .uzEn, duration: 14, today: 20_000))
        let russian = try XCTUnwrap(Plan.make(mode: .tjRu, duration: 30, today: 20_000))
        XCTAssertEqual(english.exam, .ielts)
        XCTAssertEqual(russian.exam, .torflPatent)
        XCTAssertEqual(english.daysLeft(today: 20_000), 14)
        XCTAssertEqual(english.daysLeft(today: 20_014), 0)
        XCTAssertEqual(english.daysLeft(today: 20_030), 0)
        XCTAssertNil(english.daysLeft(today: Int.min))
        XCTAssertNil(Plan.make(mode: .tjEn, duration: 1, today: 20_000))
        XCTAssertNil(Plan.make(mode: .tjEn, duration: 14, today: Int.max))
        XCTAssertNil(Plan.make(mode: .tjEn, duration: 14, today: -1))
    }

    func testSprinterUnregisteredOwnerCannotAdoptOrRewriteLegacyGlobalPlan() throws {
        let suite = "SprinterFixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousLanguage = AppLanguage.current
        defer { AppLanguage.current = previousLanguage }
        defaults.set("ielts", forKey: "sprinter_exam_tag_v2")
        defaults.set(20_000, forKey: "sprinter_target_epoch_day_v2")
        let settings = SettingsStore(defaults: defaults)
        settings.studyPlan = .plus
        let schema = Schema([FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let context = ModelContext(container)
        let profile = settings.activeProfile
        let origin = SavedWordProfileOrigin(profileID: profile.id, activation: settings.savedWordActivation,
                                            containerID: ObjectIdentifier(container))
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profile.id,
            createdAtMs: profile.createdAtMs, kind: profile.kind, activation: settings.savedWordActivation,
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let launch = WordGameLaunchOrigin(owner: owner, practiceSessionID: settings.practiceSessionID, mode: settings.studyMode)
        let frame = SettingsStore.SprinterPlanFrame(origin: launch, accessActivation: settings.writingAccessActivation,
                                                     planRevision: settings.sprinterPlanRevision,
                                                     preimage: .init(raw: nil, plan: nil))
        XCTAssertNil(settings.captureSprinterPlan(origin: launch, context: context, mountedOrigin: origin))
        XCTAssertEqual(settings.writeSprinterPlan(expected: frame, context: context, mountedOrigin: origin, duration: 14), .unavailable)
        XCTAssertEqual(defaults.string(forKey: "sprinter_exam_tag_v2"), "ielts")
        XCTAssertEqual(defaults.integer(forKey: "sprinter_target_epoch_day_v2"), 20_000)
        XCTAssertNil(defaults.object(forKey: SettingsStore.sprinterStorageKey(profileID: profile.id, createdAtMs: profile.createdAtMs)))
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
    }

    private func sampleCard(_ id: Int64, preview: String = "meaning", lang: Language = .tajik) -> WordCardCandidate {
        .init(entryId: id, language: lang, headword: "word\(id)", preview: preview, pos: nil,
              frequency: 90, topic: nil, exampleTg: nil, examplePartner: nil,
              curriculumRank: Int(id), clozeEn: "The {{word}}.")
    }

    private func readerIdentity(_ candidate: WordCardCandidate) -> WordGameReaderLookupIdentity {
        .init(entryID: candidate.entryId, language: candidate.language,
              headword: candidate.headword, preview: candidate.preview)
    }

    func testReaderBatchRejectsMappedOrAmbiguousIdentityAndMode() throws {
        let repository = NSObject()
        let otherRepository = NSObject()
        let repoID = ObjectIdentifier(repository)
        let first = sampleCard(11)
        let second = sampleCard(12)
        let identities = [readerIdentity(first), readerIdentity(second)]
        let batch = try XCTUnwrap(WordGameReaderBatch(mode: .tjEn, repositoryID: repoID, entries: identities))
        XCTAssertEqual(batch.exactOrderedCandidates([second, first])?.map(\.entryId), [11, 12])
        XCTAssertNil(batch.exactOrderedCandidates([first]))
        XCTAssertNil(batch.exactOrderedCandidates([first, first, second]))
        XCTAssertNil(batch.exactOrderedCandidates([sampleCard(11, preview: "different"), second]))
        XCTAssertNil(WordGameReaderBatch(mode: .tjEn, repositoryID: repoID, entries: [identities[0], identities[0]]))
        XCTAssertNil(WordGameReaderBatch(mode: .tjEn, repositoryID: repoID, entries: [readerIdentity(sampleCard(11, lang: .english))]))
        let ids: [Int64] = [11, 12]
        XCTAssertEqual(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: ids,
            readerBatch: batch, mode: .tjEn, repositoryID: repoID, card: first), .init(existing: false, favorite: false))
        XCTAssertNil(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: ids,
            readerBatch: batch, mode: .tjRu, repositoryID: repoID, card: first))
        XCTAssertNil(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: ids,
            readerBatch: batch, mode: .tjEn, repositoryID: ObjectIdentifier(otherRepository), card: first))
        XCTAssertNil(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: ids,
            readerBatch: batch, mode: .tjEn, repositoryID: repoID, card: sampleCard(11, preview: "different")))
        XCTAssertNil(WordGamePriorityStoragePolicy.requirements(source: .saved, priorityIDs: ids,
            readerBatch: batch, mode: .tjEn, repositoryID: repoID, card: first))
        XCTAssertNil(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: [11],
            readerBatch: batch, mode: .tjEn, repositoryID: repoID, card: first))
        XCTAssertEqual(WordGamePriorityStoragePolicy.requirements(source: .smartMix, priorityIDs: ids,
            readerBatch: nil, mode: .tjEn, repositoryID: repoID, card: first), .init(existing: true, favorite: false))
        XCTAssertEqual(WordGamePriorityStoragePolicy.requirements(source: .saved, priorityIDs: ids,
            readerBatch: nil, mode: .tjEn, repositoryID: repoID, card: first), .init(existing: true, favorite: true))
        XCTAssertEqual(WordGamePriorityStoragePolicy.requirements(source: .weakWords, priorityIDs: [],
            readerBatch: nil, mode: .tjEn, repositoryID: repoID, card: first), .init(existing: true, favorite: false))
    }

    func testReaderExactNewPriorityCanGradeButExistingMismatchStillFails() throws {
        let repository = NSObject()
        let repoID = ObjectIdentifier(repository)
        let candidate = sampleCard(41)
        let batch = try XCTUnwrap(WordGameReaderBatch(mode: .tjEn, repositoryID: repoID, entries: [readerIdentity(candidate)]))
        let requirements = try XCTUnwrap(WordGamePriorityStoragePolicy.requirements(source: .smartMix,
            priorityIDs: [41], readerBatch: batch, mode: .tjEn, repositoryID: repoID, card: candidate))
        let schema = Schema([FlashcardProgress.self, DailyStudyLog.self, ErrorEventRecord.self, FavoriteItem.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        let request = WordGameGradeRequest(card: candidate, isCorrect: true, usedHintOrNearMiss: false,
            responseMs: 2000, wasRetriedInRound: false, skill: .production, confidence: nil,
            isCollocation: false, isFormPrompt: true, ratingOverride: nil, sessionID: "reader-fixture",
            actualText: "answer", requireExistingCard: requirements.existing,
            requireMatchingFavorite: requirements.favorite, now: Date(timeIntervalSince1970: 1_800_000_000))
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        let existing = FlashcardProgress(entryId: 41, lang: candidate.language.rawValue,
                                         headword: candidate.headword, preview: "old unresolved meaning")
        mounted.insert(existing)
        try mounted.save()
        XCTAssertThrowsError(try WordGameOwnedWriter.grade(request, container: container, authorize: { true }))
        let check = ModelContext(container)
        XCTAssertEqual(try check.fetch(FetchDescriptor<FlashcardProgress>()).first?.preview, "old unresolved meaning")
        XCTAssertTrue(try check.fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
        mounted.delete(existing)
        try mounted.save()
        _ = try WordGameOwnedWriter.grade(request, container: container, authorize: { true })
        let after = ModelContext(container)
        XCTAssertEqual(try after.fetch(FetchDescriptor<FlashcardProgress>()).first?.preview, candidate.preview)
        XCTAssertEqual(try after.fetch(FetchDescriptor<DailyStudyLog>()).first?.wordsReviewed, 1)
        XCTAssertTrue(try after.fetch(FetchDescriptor<FavoriteItem>()).isEmpty)
    }
}
