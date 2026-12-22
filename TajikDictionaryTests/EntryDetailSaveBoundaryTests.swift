import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

/// Exercises EntryDetail's real receipt and isolated throwing writer + readback boundary.
@MainActor
final class EntryDetailSaveBoundaryTests: XCTestCase {
    private enum Abort: Error { case beforeSave }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeContainer(_ url: URL) throws -> ModelContainer {
        let schema = Schema([FavoriteItem.self, HistoryItem.self, FlashcardProgress.self, DailyStudyLog.self])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)]
        )
    }

    private func fileURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("EntryDetailBoundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir.appendingPathComponent("entrydetail.store")
    }

    private func reader(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    func testReceiptRejectsStaleStoreAndSameIDProfileReplacementABA() throws {
        let suite = "EntryDetailReceipt-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profile = settings.activeProfile
        let storeA = NSObject()
        let storeB = NSObject()
        let contextA = NSObject()
        let visit = UUID()
        let base = EntryDetailActionReceipt(
            settingsID: ObjectIdentifier(settings),
            profileIDBytes: Data(profile.id.utf8),
            profileCreatedAtMs: profile.createdAtMs,
            role: profile.kind,
            activation: settings.savedWordActivation,
            contextID: ObjectIdentifier(contextA),
            containerID: ObjectIdentifier(storeA),
            dictionaryMode: settings.mode,
            dictionaryModeActivation: settings.dictionaryModeActivation,
            studyMode: settings.studyMode,
            practiceSessionID: settings.practiceSessionID,
            routeEntryID: 42,
            routeVisitID: visit
        )

        // Same profile ID replaced A -> B -> A must invalidate via activation and/or createdAtMs.
        let originalProfiles = settings.profiles
        let replacementProfile = LearnerProfile(
            id: profile.id,
            name: profile.name,
            avatar: profile.avatar,
            colorHex: profile.colorHex,
            kind: profile.kind,
            createdAtMs: profile.createdAtMs + 1
        )
        let oldActivation = settings.savedWordActivation
        settings.profiles = [replacementProfile]
        XCTAssertNotEqual(settings.savedWordActivation, oldActivation)
        settings.profiles = originalProfiles
        XCTAssertNotEqual(settings.savedWordActivation, oldActivation)
        XCTAssertNotEqual(base.activation, settings.savedWordActivation)

        // Stale store container ID never matches.
        let staleStore = EntryDetailActionReceipt(
            settingsID: base.settingsID,
            profileIDBytes: base.profileIDBytes,
            profileCreatedAtMs: base.profileCreatedAtMs,
            role: base.role,
            activation: base.activation,
            contextID: base.contextID,
            containerID: ObjectIdentifier(storeB),
            dictionaryMode: base.dictionaryMode,
            dictionaryModeActivation: base.dictionaryModeActivation,
            studyMode: base.studyMode,
            practiceSessionID: base.practiceSessionID,
            routeEntryID: base.routeEntryID,
            routeVisitID: base.routeVisitID
        )
        XCTAssertNotEqual(base, staleStore)

        // Unregistered container capture fails closed without lazily opening a store.
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let ctx = ModelContext(container)
        let origin = SavedWordProfileOrigin(
            profileID: profile.id,
            activation: settings.savedWordActivation,
            containerID: ObjectIdentifier(container)
        )
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
        XCTAssertNil(EntryDetailActionReceipt.capture(
            settings: settings,
            context: ctx,
            mountedOrigin: origin,
            routeEntryID: 42,
            routeVisitID: visit
        ))
        XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
    }

    func testReceiptRejectsModeAndRouteChanges() {
        let settings = NSObject()
        let context = NSObject()
        let store = NSObject()
        let activation = UUID()
        let modeActivation = UUID()
        let session = UUID()
        let visit = UUID()
        let base = EntryDetailActionReceipt(
            settingsID: ObjectIdentifier(settings),
            profileIDBytes: Data("default".utf8),
            profileCreatedAtMs: 1,
            role: .adult,
            activation: activation,
            contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(store),
            dictionaryMode: .tjEn,
            dictionaryModeActivation: modeActivation,
            studyMode: .tjEn,
            practiceSessionID: session,
            routeEntryID: 100,
            routeVisitID: visit
        )
        // Mode ABA changes dictionaryModeActivation.
        XCTAssertNotEqual(base, EntryDetailActionReceipt(
            settingsID: base.settingsID, profileIDBytes: base.profileIDBytes,
            profileCreatedAtMs: base.profileCreatedAtMs, role: base.role,
            activation: base.activation, contextID: base.contextID, containerID: base.containerID,
            dictionaryMode: .tjEn, dictionaryModeActivation: UUID(),
            studyMode: base.studyMode, practiceSessionID: base.practiceSessionID,
            routeEntryID: base.routeEntryID, routeVisitID: base.routeVisitID
        ))
        // Different route entry or remount visit ID.
        XCTAssertNotEqual(base, EntryDetailActionReceipt(
            settingsID: base.settingsID, profileIDBytes: base.profileIDBytes,
            profileCreatedAtMs: base.profileCreatedAtMs, role: base.role,
            activation: base.activation, contextID: base.contextID, containerID: base.containerID,
            dictionaryMode: base.dictionaryMode, dictionaryModeActivation: base.dictionaryModeActivation,
            studyMode: base.studyMode, practiceSessionID: base.practiceSessionID,
            routeEntryID: 101, routeVisitID: base.routeVisitID
        ))
        XCTAssertNotEqual(base, EntryDetailActionReceipt(
            settingsID: base.settingsID, profileIDBytes: base.profileIDBytes,
            profileCreatedAtMs: base.profileCreatedAtMs, role: base.role,
            activation: base.activation, contextID: base.contextID, containerID: base.containerID,
            dictionaryMode: base.dictionaryMode, dictionaryModeActivation: base.dictionaryModeActivation,
            studyMode: base.studyMode, practiceSessionID: base.practiceSessionID,
            routeEntryID: base.routeEntryID, routeVisitID: UUID()
        ))
    }

    func testFailedOrUnknownSaveBlocksGreenStateAndNavigation() {
        let notAttempted = EntryDetailWriteUIOutcome.failed(.notAttempted)
        XCTAssertFalse(notAttempted.showsGreenSavedState)
        XCTAssertFalse(notAttempted.allowsNavigation)
        XCTAssertEqual(notAttempted.error, .notAttempted)

        let unconfirmed = EntryDetailWriteUIOutcome.failed(.saveUnconfirmed)
        XCTAssertFalse(unconfirmed.showsGreenSavedState)
        XCTAssertFalse(unconfirmed.allowsNavigation)
        XCTAssertEqual(unconfirmed.error, .saveUnconfirmed)

        let ok = EntryDetailWriteUIOutcome.confirmed
        XCTAssertTrue(ok.showsGreenSavedState)
        XCTAssertTrue(ok.allowsNavigation)
        XCTAssertNil(ok.error)
    }

    func testQueueForPracticeCreatesCardWithoutLastReviewedAndNeverResetsExistingSchedule() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)

        // New card is queued with lastReviewedAt == nil (not counted as already studied).
        let queued = try EntryDetailOwnedWriter.queueForPractice(
            entryId: 10, lang: "tg", headword: "китоб", preview: "book",
            now: now, container: container, authorize: { true }
        )
        guard case .queued(let created) = queued else {
            return XCTFail("Expected newly queued card")
        }
        XCTAssertEqual(created.masteryStage, 0)
        XCTAssertNil(created.lastReviewedAt)
        XCTAssertEqual(created.repetitions, 0)

        // Seed a mature existing card and confirm queueForPractice NEVER resets its schedule.
        let seeded = ModelContext(container)
        seeded.autosaveEnabled = false
        let existingReview = now.addingTimeInterval(-3 * FsrsScheduler.daySeconds)
        let existingDue = now.addingTimeInterval(21 * FsrsScheduler.daySeconds)
        seeded.insert(FlashcardProgress(
            entryId: 20, lang: "tg", headword: "хона", preview: "house",
            repetitions: 6, intervalDays: 21, easeFactor: 2.7,
            nextReviewAt: existingDue, masteryStage: 3, stabilityDays: 24.5,
            lapses: 1, lastReviewedAt: existingReview, isKnownSkipped: false
        ))
        try seeded.save()

        let preserved = try EntryDetailOwnedWriter.queueForPractice(
            entryId: 20, lang: "tg", headword: "хона", preview: "house",
            now: now, container: container, authorize: { true }
        )
        guard case .alreadyQueuedPreserved(let snap) = preserved else {
            return XCTFail("Expected existing schedule to be preserved")
        }
        XCTAssertEqual(snap.masteryStage, 3)
        XCTAssertEqual(snap.stabilityDays, 24.5, accuracy: 0.0001)
        XCTAssertEqual(snap.repetitions, 6)
        XCTAssertEqual(snap.lapses, 1)
        XCTAssertEqual(snap.nextReviewAt, existingDue)
        XCTAssertEqual(snap.lastReviewedAt, existingReview)

        // Mismatched word identity under same numeric ID fails closed.
        XCTAssertThrowsError(try EntryDetailOwnedWriter.queueForPractice(
            entryId: 20, lang: "tg", headword: "дигар", preview: "other",
            now: now, container: container, authorize: { true }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }

        // Durable readback confirms schedule untouched.
        let fresh = reader(container)
        let card20 = try XCTUnwrap(try fresh.fetch(FetchDescriptor<FlashcardProgress>(
            predicate: #Predicate { $0.entryId == 20 }
        )).first)
        XCTAssertEqual(card20.masteryStage, 3)
        XCTAssertEqual(card20.stabilityDays, 24.5, accuracy: 0.0001)
        XCTAssertEqual(card20.intervalDays, 21)
        XCTAssertEqual(card20.repetitions, 6)
        XCTAssertEqual(card20.nextReviewAt, existingDue)
    }

    func testToggleFavoritePersistsWithReadbackAndLeavesDirtyMountedContextUntouched() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let mounted = container.mainContext
        mounted.autosaveEnabled = false
        let unrelated = FavoriteItem(entryId: 99, lang: "en", headword: "other", preview: "committed")
        mounted.insert(unrelated)
        try mounted.save()
        unrelated.preview = "dirty-pending"

        let saved = try EntryDetailOwnedWriter.toggleFavorite(
            entryId: 50, lang: "tg", headword: "салом", preview: "hello",
            container: container, authorize: { true }
        )
        XCTAssertEqual(saved, .saved)
        XCTAssertTrue(mounted.hasChanges)
        XCTAssertEqual(unrelated.preview, "dirty-pending")

        let fresh = reader(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FavoriteItem>(
            predicate: #Predicate { $0.entryId == 50 }
        )).first?.headword, "салом")
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FavoriteItem>(
            predicate: #Predicate { $0.entryId == 99 }
        )).first?.preview, "committed")

        let removed = try EntryDetailOwnedWriter.toggleFavorite(
            entryId: 50, lang: "tg", headword: "салом", preview: "hello",
            container: container, authorize: { true }
        )
        XCTAssertEqual(removed, .removed)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<FavoriteItem>(
            predicate: #Predicate { $0.entryId == 50 }
        )).isEmpty)
        mounted.rollback()
    }

    func testAbortedOrStaleFavoriteAndMarkKnownCommitNothing() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)

        XCTAssertThrowsError(try EntryDetailOwnedWriter.toggleFavorite(
            entryId: 60, lang: "tg", headword: "об", preview: "water",
            container: container, authorize: { false }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }
        XCTAssertThrowsError(try EntryDetailOwnedWriter.toggleFavorite(
            entryId: 60, lang: "tg", headword: "об", preview: "water",
            container: container, authorize: { true },
            beforeSave: { throw Abort.beforeSave }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }
        XCTAssertThrowsError(try EntryDetailOwnedWriter.markKnown(
            entryId: 61, lang: "tg", headword: "нон", preview: "bread",
            now: now, container: container, authorize: { true },
            beforeSave: { throw Abort.beforeSave }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }
        let fresh = reader(container)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<FavoriteItem>()).isEmpty)
        XCTAssertTrue(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).isEmpty)
    }

    func testOwnerLossAfterSaveReturnsSaveUnconfirmed() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        var checks = 0
        XCTAssertThrowsError(try EntryDetailOwnedWriter.toggleFavorite(
            entryId: 70, lang: "tg", headword: "рӯз", preview: "day",
            container: container, authorize: { checks += 1; return checks <= 2 }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .saveUnconfirmed)
        }
    }

    func testMarkKnownPreservesExistingRepsAndRejectsIdentityMismatch() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        let setup = ModelContext(container)
        setup.autosaveEnabled = false
        setup.insert(FlashcardProgress(
            entryId: 80, lang: "tg", headword: "шаҳр", preview: "city",
            repetitions: 3, intervalDays: 5, easeFactor: 2.5,
            nextReviewAt: now.addingTimeInterval(5 * FsrsScheduler.daySeconds),
            masteryStage: 2, stabilityDays: 6.0, lapses: 1,
            lastReviewedAt: now.addingTimeInterval(-FsrsScheduler.daySeconds),
            isKnownSkipped: false, productionReps: 2
        ))
        try setup.save()

        XCTAssertThrowsError(try EntryDetailOwnedWriter.markKnown(
            entryId: 80, lang: "tg", headword: "хато", preview: "wrong",
            now: now, container: container, authorize: { true }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }

        let res = try EntryDetailOwnedWriter.markKnown(
            entryId: 80, lang: "tg", headword: "шаҳр", preview: "city",
            now: now, container: container, authorize: { true }
        )
        guard case .markedKnown(let snap) = res else {
            return XCTFail("Expected markedKnown")
        }
        XCTAssertTrue(snap.isKnownSkipped)
        XCTAssertEqual(snap.masteryStage, 4)
        XCTAssertEqual(snap.repetitions, 3)
        XCTAssertEqual(snap.lapses, 1)

        // New markKnown card does not grant a fake review repetition.
        let newRes = try EntryDetailOwnedWriter.markKnown(
            entryId: 81, lang: "tg", headword: "боғ", preview: "garden",
            now: now, container: container, authorize: { true }
        )
        guard case .markedKnown(let newSnap) = newRes else {
            return XCTFail("Expected markedKnown for new card")
        }
        XCTAssertEqual(newSnap.repetitions, 0)
        XCTAssertTrue(newSnap.isKnownSkipped)
        XCTAssertTrue(try reader(container).fetch(FetchDescriptor<DailyStudyLog>()).isEmpty)
    }

    func testRecordHistoryCommitsInIsolatedContextWithReadbackAndRejectsMismatch() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)

        try EntryDetailOwnedWriter.recordHistory(
            entryId: 90, lang: "tg", headword: "кишвар", preview: "country",
            now: now, container: container, authorize: { true }
        )
        try EntryDetailOwnedWriter.recordHistory(
            entryId: 90, lang: "tg", headword: "кишвар", preview: "country",
            now: now.addingTimeInterval(60), container: container, authorize: { true }
        )
        XCTAssertThrowsError(try EntryDetailOwnedWriter.recordHistory(
            entryId: 90, lang: "tg", headword: "дигар", preview: "other",
            now: now, container: container, authorize: { true }
        )) {
            XCTAssertEqual($0 as? EntryDetailWriteError, .notAttempted)
        }
        let saved = try XCTUnwrap(try reader(container).fetch(FetchDescriptor<HistoryItem>(
            predicate: #Predicate { $0.entryId == 90 }
        )).first)
        XCTAssertEqual(saved.lookupCount, 2)
        XCTAssertEqual(saved.headword, "кишвар")
    }

    func testSaveAndLearnCommitsBothOrNeitherAndProtectsAnExistingMeaning() throws {
        let url = try fileURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let container = try makeContainer(url)
        func save(_ preview: String, fail: Bool = false) throws -> EntryDetailQueueResult {
            try EntryDetailOwnedWriter.queueForPractice(
                entryId: 42, lang: "en", headword: "bank", preview: preview, saveFavorite: true,
                now: now, container: container, authorize: { true },
                beforeSave: { if fail { throw Abort.beforeSave } })
        }
        XCTAssertThrowsError(try save("river shore", fail: true))
        let empty = reader(container)
        XCTAssertEqual(try empty.fetchCount(FetchDescriptor<FavoriteItem>()), 0)
        XCTAssertEqual(try empty.fetchCount(FetchDescriptor<FlashcardProgress>()), 0)
        guard case .queued(let snapshot) = try save("river shore") else { return XCTFail("Expected new card") }
        XCTAssertEqual(try save("river shore"), .alreadyQueuedPreserved(snapshot))
        XCTAssertThrowsError(try save("financial institution"))
        for (preview, expected) in [("financial institution", true), ("river shore", false)] {
            XCTAssertThrowsError(try EntryDetailOwnedWriter.toggleFavorite(
                entryId: 42, lang: "en", headword: "bank", preview: preview, expectedSaved: expected,
                container: container, authorize: { true }))
        }
        let fresh = reader(container)
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FavoriteItem>()).map(\.preview), ["river shore"])
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<FlashcardProgress>()).map(\.snapshot), [snapshot])
    }
}
