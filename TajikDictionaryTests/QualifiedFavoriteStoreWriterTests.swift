import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class QualifiedFavoriteStoreWriterTests: XCTestCase {
    private let scope = QualifiedFavoriteStoreScope(profileIDBytes: Data("fixture-learner".utf8),
        profileCreatedAtMs: 42, incarnation: "00000000-0000-4000-8000-000000000001")
    private let identity = QualifiedFavoriteOperationIdentity(
        packageSha256: String(repeating: "a", count: 64), entryId: 42,
        rowFingerprint: "36a0013ffe72a6daf0da775b257c8e690ae545eedd1287af7fbf9e7fbf7487ae")
    private let snapshot = QualifiedFavoriteOperationSnapshot(lang: "tg", headword: "китоб",
        preview: "book", previewTarget: "en", addedAtMs: 1_700_000_000_000)

    private func operation(_ kind: QualifiedFavoriteOperationKind, id: String,
                           parent: String? = nil, identity: QualifiedFavoriteOperationIdentity? = nil,
                           snapshot: QualifiedFavoriteOperationSnapshot? = nil) -> QualifiedFavoriteOperation {
        .init(operationId: id, parentOperationId: parent, kind: kind,
              identity: identity ?? self.identity, snapshot: snapshot ?? self.snapshot,
              occurredAtMs: 1_690_000_000_000)
    }

    private var save: QualifiedFavoriteOperation {
        operation(.save, id: "00000000-0000-4000-8000-000000000002")
    }
    private var deletion: QualifiedFavoriteOperation {
        operation(.delete, id: "00000000-0000-4000-8000-000000000003", parent: save.operationId)
    }

    private func selection(_ op: QualifiedFavoriteOperation) -> QualifiedFavoriteStoreSelection {
        .init(identity: op.identity, lang: op.snapshot.lang, headword: op.snapshot.headword,
              preview: op.snapshot.preview, previewTarget: op.snapshot.previewTarget)
    }

    @MainActor
    private func urlFixture(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory.appendingPathComponent("learning-fixture.store"))
    }

    @MainActor
    private func open(_ url: URL, schema: Schema, allowsSave: Bool = true) throws -> ModelContainer {
        let config = ModelConfiguration(schema: schema, url: url, allowsSave: allowsSave, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    // These call the actual lower-level store transaction with synthetic
    // admitted input. They do not claim real dictionary/package or mounted
    // Settings owner admission has run.
    @MainActor
    private func apply(_ op: QualifiedFavoriteOperation, in container: ModelContainer,
                       owner: QualifiedFavoriteStoreScope? = nil, register: Bool = false,
                       tombstones: Set<Int64>? = []) -> QualifiedFavoriteStoreResult {
        QualifiedFavoriteStoreWriter.apply(container: container, scope: owner ?? scope,
            allowFirstRegistration: register, selection: selection(op),
            legacyTombstoneIDs: tombstones, operation: op)
    }

    @MainActor
    private func counts(_ container: ModelContainer) throws -> [Int] {
        let context = ModelContext(container)
        return try [context.fetchCount(FetchDescriptor<QualifiedFavoriteLearnerRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>())]
    }

    @MainActor
    func testOldFileReopensAdditiveAndPreservesOriginalModelsWithoutBackfill() throws {
        try urlFixture { url in
            // Real original schema and on-disk store, not a synthetic migration
            // mapper. If SwiftData cannot reopen it, this test fails: never reset.
            do {
                let old = try open(url, schema: QualifiedFavoriteStoreSchema.legacy)
                let context = ModelContext(old)
                context.autosaveEnabled = false
                context.insert(FavoriteItem(entryId: 91, lang: "tg", headword: "old-word", preview: "old-preview"))
                context.insert(HistoryItem(entryId: 42, lang: "tg", headword: "old-history", preview: "old-gloss"))
                context.insert(FlashcardProgress(entryId: 42, lang: "tg", headword: "old-card", preview: "old-answer",
                    repetitions: 7, masteryStage: 3, productionReps: 4, contextReps: 2))
                context.insert(DailyStudyLog(dateKey: "2026-01-01", wordsReviewed: 19, xpEarned: 99))
                context.insert(WeeklyChallengeRecord(weekKey: "2026-W01", bestScore: 11))
                context.insert(LeaderboardPeerEntry(senderTag: 123, name: "historical-peer"))
                context.insert(CoinTransactionRecord(id: "historic", amount: 9, kind: "old", reason: "fixture"))
                context.insert(WeeklyHabitRecord(weekKey: "2026-W01", goalDays: 3, completedDays: 2))
                context.insert(GrammarTopicProgressRecord(topicId: "fixture-topic", unitId: "fixture-unit", levelId: "A1", bestScorePct: 71))
                context.insert(GrammarTestAttemptRecord(id: "attempt", scope: "topic", targetId: "fixture-topic",
                    scorePct: 71, correctCount: 5, totalCount: 7, passed: true))
                context.insert(ErrorEventRecord(id: "old-error", category: "fixture", source: "fixture",
                    itemId: "42", sessionId: "old", expectedText: "before", actualText: "after"))
                context.insert(ReaderDocumentRecord(id: "old-reader", title: "old", format: "txt", bodyText: "retained"))
                context.insert(MediaLessonProgressRecord(lessonId: "old-media", seriesId: "old", lastPositionMs: 9))
                context.insert(ChunkCardRecord(id: "chunk", phrase: "old phrase", normalizedKey: "old phrase", baseEntryId: 42))
                context.insert(GradedStoryProgressRecord(storyId: "old-story", completed: true, comprehensionScore: 83))
                try context.save()
            }
            do {
                let new = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
                XCTAssertEqual(try counts(new), [0, 0, 0, 0])
                let context = ModelContext(new)
                XCTAssertEqual(try context.fetch(FetchDescriptor<FavoriteItem>()).first?.headword, "old-word")
                XCTAssertEqual(try context.fetch(FetchDescriptor<HistoryItem>()).first?.headword, "old-history")
                let card = try XCTUnwrap(context.fetch(FetchDescriptor<FlashcardProgress>()).first)
                XCTAssertEqual(card.headword, "old-card")
                XCTAssertEqual(card.repetitions, 7)
                XCTAssertEqual(card.masteryStage, 3)
                XCTAssertEqual(card.productionReps, 4)
                XCTAssertEqual(card.contextReps, 2)
                XCTAssertEqual(try context.fetch(FetchDescriptor<DailyStudyLog>()).first?.xpEarned, 99)
                XCTAssertEqual(try context.fetch(FetchDescriptor<WeeklyChallengeRecord>()).first?.bestScore, 11)
                XCTAssertEqual(try context.fetch(FetchDescriptor<LeaderboardPeerEntry>()).first?.name, "historical-peer")
                XCTAssertEqual(try context.fetch(FetchDescriptor<CoinTransactionRecord>()).first?.amount, 9)
                XCTAssertEqual(try context.fetch(FetchDescriptor<WeeklyHabitRecord>()).first?.completedDays, 2)
                XCTAssertEqual(try context.fetch(FetchDescriptor<GrammarTopicProgressRecord>()).first?.bestScorePct, 71)
                XCTAssertEqual(try context.fetch(FetchDescriptor<GrammarTestAttemptRecord>()).first?.correctCount, 5)
                XCTAssertEqual(try context.fetch(FetchDescriptor<ErrorEventRecord>()).first?.actualText, "after")
                XCTAssertEqual(try context.fetch(FetchDescriptor<ReaderDocumentRecord>()).first?.bodyText, "retained")
                XCTAssertEqual(try context.fetch(FetchDescriptor<MediaLessonProgressRecord>()).first?.lastPositionMs, 9)
                XCTAssertEqual(try context.fetch(FetchDescriptor<ChunkCardRecord>()).first?.baseEntryId, 42)
                XCTAssertEqual(try context.fetch(FetchDescriptor<GradedStoryProgressRecord>()).first?.comprehensionScore, 83)
                XCTAssertEqual(apply(save, in: new, register: true), .committed(tip: save.operationId, isSaved: true))
            }
            let reopened = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(try counts(reopened), [1, 1, 1, 0])
            let context = ModelContext(reopened)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
            XCTAssertEqual(try context.fetch(FetchDescriptor<FlashcardProgress>()).first?.repetitions, 7)
            XCTAssertEqual(try context.fetch(FetchDescriptor<HistoryItem>()).first?.headword, "old-history")
        }
    }

    @MainActor
    func testAppendDeleteReplayAndReopenKeepExactTombstoneAndDoNotChangeOldRows() throws {
        try urlFixture { url in
            do {
                let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
                XCTAssertEqual(apply(save, in: container), .refused)
                XCTAssertEqual(try counts(container), [0, 0, 0, 0])
                XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
                XCTAssertEqual(apply(save, in: container), .alreadyCommitted(tip: save.operationId, isSaved: true))
                XCTAssertEqual(apply(deletion, in: container), .committed(tip: deletion.operationId, isSaved: false))
                XCTAssertEqual(apply(save, in: container), .alreadyCommitted(tip: deletion.operationId, isSaved: false))
                XCTAssertEqual(apply(deletion, in: container), .alreadyCommitted(tip: deletion.operationId, isSaved: false))
                XCTAssertEqual(try counts(container), [1, 2, 1, 0])
            }
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            let context = ModelContext(container)
            let tip = try XCTUnwrap(context.fetch(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()).first)
            let payload = try XCTUnwrap(QualifiedFavoriteOperationCodec.decode(tip.payload))
            XCTAssertEqual(payload.operations, [deletion])
            XCTAssertEqual(payload.operations.first?.snapshot, snapshot)
            XCTAssertEqual(apply(deletion, in: container), .alreadyCommitted(tip: deletion.operationId, isSaved: false))
            XCTAssertEqual(try counts(container), [1, 2, 1, 0])
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 0)
        }
    }

    @MainActor
    func testLegacyCollisionUnknownTombstonesWrongOwnerAndReusedPackageNeverMutate() throws {
        try urlFixture { url in
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(apply(save, in: container, register: true, tombstones: nil), .refused)
            XCTAssertEqual(apply(save, in: container, register: true, tombstones: [42]), .refused)
            let old = ModelContext(container)
            old.autosaveEnabled = false
            old.insert(FavoriteItem(entryId: 42, lang: "tg", headword: snapshot.headword, preview: snapshot.preview))
            try old.save()
            XCTAssertEqual(apply(save, in: container, register: true), .refused)
            XCTAssertEqual(try counts(container), [0, 0, 0, 0])
            XCTAssertEqual(try old.fetchCount(FetchDescriptor<FavoriteItem>()), 1)

            // Independent fresh exact slot, not a conversion of the old row.
            let secondIdentity = QualifiedFavoriteOperationIdentity(packageSha256: identity.packageSha256,
                entryId: 43, rowFingerprint: identity.rowFingerprint)
            let second = operation(.save, id: "00000000-0000-4000-8000-000000000004", identity: secondIdentity)
            XCTAssertEqual(apply(second, in: container, register: true), .committed(tip: second.operationId, isSaved: true))
            let newPackage = QualifiedFavoriteOperationIdentity(packageSha256: String(repeating: "b", count: 64),
                entryId: 43, rowFingerprint: identity.rowFingerprint)
            XCTAssertEqual(apply(operation(.save, id: "00000000-0000-4000-8000-000000000005", identity: newPackage),
                                 in: container), .refused)
            let wrong = QualifiedFavoriteStoreScope(profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: 43, incarnation: scope.incarnation)
            XCTAssertEqual(apply(second, in: container, owner: wrong, register: true), .refused)
            let replacement = QualifiedFavoriteStoreScope(profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: scope.profileCreatedAtMs, incarnation: "00000000-0000-4000-8000-000000000009")
            XCTAssertEqual(apply(second, in: container, owner: replacement, register: true), .refused)
            XCTAssertEqual(try counts(container), [1, 1, 1, 0])
            XCTAssertEqual(try old.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
        }
    }

    @MainActor
    func testRawUnresolvedInboxPreservesExactBytesAndBlocksMutation() throws {
        try urlFixture { url in
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
            // Direct synthetic fixture; actual inbox write admission not provided.
            let bytes = Data("{ \"favorites\" : [ ], \"unknown\" : true }".utf8)
            let digest = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes))
            let context = ModelContext(container)
            context.autosaveEnabled = false
            context.insert(try XCTUnwrap(QualifiedFavoriteLegacyInboxRecord.make(
                learnerIncarnationUuid: scope.incarnation, source: .legacyV1, payload: bytes, receivedAtMs: nil)))
            XCTAssertNil(QualifiedFavoriteLegacyInboxRecord.make(learnerIncarnationUuid: scope.incarnation,
                source: .legacyV1, payload: Data(), receivedAtMs: nil))
            XCTAssertNil(QualifiedFavoriteLegacyInboxRecord.make(learnerIncarnationUuid: "unknown",
                source: .legacyV1, payload: bytes, receivedAtMs: nil))
            try context.save()
            XCTAssertEqual(apply(deletion, in: container), .refused)
            let read = ModelContext(container)
            let record = try XCTUnwrap(read.fetch(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()).first)
            XCTAssertEqual(record.payload, bytes)
            XCTAssertEqual(record.payloadSha256, digest)
            XCTAssertEqual(record.byteLength, bytes.count)
            XCTAssertEqual(try counts(container), [1, 1, 1, 1])
        }
    }

    @MainActor
    func testActualReadOnlySaveFailureDoesNotAcknowledgeOrPartiallyCommit() throws {
        try urlFixture { url in
            do {
                let initial = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
                XCTAssertEqual(try counts(initial), [0, 0, 0, 0])
            }
            do {
                let readOnly = try open(url, schema: QualifiedFavoriteStoreSchema.additive, allowsSave: false)
                // Real SwiftData save on a read-only file configuration; no
                // injected pre-save error standing in for a commit failure.
                XCTAssertEqual(apply(save, in: readOnly, register: true), .unconfirmed)
            }
            let reopened = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(try counts(reopened), [0, 0, 0, 0])
        }
    }

    // Synthetic mounted receipt for lower-level file transaction tests only.
    // The production mounted adapter must capture the actual registered
    // Settings/context/profile receipt; this fixture does not claim that gate.
    @MainActor
    private func inboxOrigin(_ container: ModelContainer, owner: QualifiedFavoriteStoreScope? = nil)
        -> QualifiedFavoriteMountedStoreOrigin {
        let owner = owner ?? scope
        return .init(settingsID: ObjectIdentifier(container), profileIDBytes: owner.profileIDBytes,
            profileCreatedAtMs: owner.profileCreatedAtMs, role: "adult", activation: UUID(),
            contextID: ObjectIdentifier(container.mainContext), containerID: ObjectIdentifier(container),
            dictionaryMode: .tjEn)
    }

    @MainActor
    private func authorizeInbox(_ bytes: Data, origin: QualifiedFavoriteMountedStoreOrigin,
                                owner: QualifiedFavoriteStoreScope? = nil) -> QualifiedFavoriteInboxCaptureAuthorization? {
        QualifiedFavoriteStoreWriter.authorizeExplicitRawCustody(
            scope: owner ?? scope, expectedOrigin: origin, original: bytes)
    }

    @MainActor
    private func retainInbox(_ bytes: Data, authorization: QualifiedFavoriteInboxCaptureAuthorization,
                             container: ModelContainer, origin: QualifiedFavoriteMountedStoreOrigin,
                             owner: QualifiedFavoriteStoreScope? = nil, time: Int64? = 123)
        -> QualifiedFavoriteInboxCaptureResult {
        QualifiedFavoriteStoreWriter.retainLegacyBackup(container: container, scope: owner ?? scope,
            expectedOrigin: origin, original: bytes, authorization: authorization, receivedAtMs: time)
    }

    @MainActor
    func testOpaqueLegacyTypesAndExactRawReplaySurviveReopenWithoutImport() throws {
        try urlFixture { url in
            let fixtures: [(Data, QualifiedFavoriteInboxSource)] = [
                (Data(" [ { \"entryId\" : 42, \"unknown\" : true } ] ".utf8), .legacyList),
                (Data("{ \"favorites\" : [], \"unknown\" : { \"x\" : 42 } }".utf8), .legacySingleUnversioned),
                (Data("{\"version\":1,\"favorites\":[]}".utf8), .legacyV1),
                (Data("{\"version\":2,\"favorites\":[],\"flashcards\":[]}".utf8), .legacyV2),
            ]
            do {
                let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
                XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
                let old = ModelContext(container)
                old.autosaveEnabled = false
                old.insert(FavoriteItem(entryId: 91, lang: "tg", headword: "old", preview: "old"))
                old.insert(FlashcardProgress(entryId: 42, lang: "tg", headword: "old-card", preview: "old", repetitions: 5))
                try old.save()
                let origin = inboxOrigin(container)
                for (bytes, label) in fixtures {
                    let digest = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes))
                    let permission = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
                    XCTAssertEqual(retainInbox(bytes, authorization: permission, container: container, origin: origin),
                                   .retained(digest: digest, source: label))
                    XCTAssertEqual(retainInbox(bytes, authorization: permission, container: container, origin: origin), .refused)
                    let replay = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
                    XCTAssertEqual(retainInbox(bytes, authorization: replay, container: container, origin: origin, time: 999),
                                   .alreadyRetained(digest: digest, source: label))
                }
                XCTAssertEqual(try counts(container), [1, 1, 1, 4])
            }
            let reopened = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            let context = ModelContext(reopened)
            let rows = try context.fetch(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>())
            XCTAssertEqual(rows.count, 4)
            for (bytes, label) in fixtures {
                let digest = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes))
                let row = try XCTUnwrap(rows.first { $0.payloadSha256 == digest })
                XCTAssertEqual(row.payload, bytes)
                XCTAssertEqual(row.byteLength, bytes.count)
                XCTAssertEqual(row.sourceKind, label.rawValue)
                XCTAssertEqual(row.learnerIncarnationUuid, scope.incarnation)
                XCTAssertEqual(row.receivedAtMs, 123)
            }
            XCTAssertEqual(try context.fetch(FetchDescriptor<FavoriteItem>()).first?.entryId, 91)
            XCTAssertEqual(try context.fetch(FetchDescriptor<FlashcardProgress>()).first?.repetitions, 5)
            XCTAssertEqual(try counts(reopened), [1, 1, 1, 4])
        }
    }

    @MainActor
    func testCaptureDeniesNoPersistedOwnerWrongScopeAndConsumesMismatchedBytes() throws {
        try urlFixture { url in
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            let origin = inboxOrigin(container)
            let bytes = Data("{\"favorites\":[]}".utf8)
            let different = Data(" {\"favorites\":[]} ".utf8)
            let noOwner = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
            XCTAssertEqual(retainInbox(bytes, authorization: noOwner, container: container, origin: origin), .refused)
            XCTAssertEqual(try counts(container), [0, 0, 0, 0])
            XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
            XCTAssertEqual(retainInbox(bytes, authorization: noOwner, container: container, origin: origin), .refused)

            let permission = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
            XCTAssertEqual(retainInbox(different, authorization: permission, container: container, origin: origin), .refused)
            XCTAssertEqual(retainInbox(bytes, authorization: permission, container: container, origin: origin), .refused)
            let other = QualifiedFavoriteStoreScope(profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: 43, incarnation: scope.incarnation)
            let otherOrigin = inboxOrigin(container, owner: other)
            let wrong = try XCTUnwrap(authorizeInbox(bytes, origin: otherOrigin, owner: other))
            XCTAssertEqual(retainInbox(bytes, authorization: wrong, container: container, origin: otherOrigin, owner: other), .refused)
            let newOrigin = inboxOrigin(container)
            let stale = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
            XCTAssertEqual(retainInbox(bytes, authorization: stale, container: container, origin: newOrigin), .refused)
            XCTAssertEqual(retainInbox(bytes, authorization: stale, container: container, origin: origin), .refused)
            XCTAssertEqual(try counts(container), [1, 1, 1, 0])
        }
    }

    @MainActor
    func testQualifiedSameIncarnationOpaqueOnlyAndWholeProfilesOrHybridStayExternal() throws {
        try urlFixture { url in
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
            let origin = inboxOrigin(container)
            let envelope = QualifiedFavoriteOperationEnvelope(learnerIncarnation: scope.incarnation,
                operations: [save, deletion], legacyUnresolved: ["opaque legacy"])
            let encoded = try XCTUnwrap(QualifiedFavoriteOperationCodec.encode(envelope))
            var raw = Data(" \n".utf8)
            raw.append(encoded)
            raw.append(Data("\n ".utf8))
            let permission = try XCTUnwrap(authorizeInbox(raw, origin: origin))
            let digest = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: raw))
            XCTAssertEqual(retainInbox(raw, authorization: permission, container: container, origin: origin),
                .retained(digest: digest, source: .qualifiedV3Unresolved))
            let differentOwner = QualifiedFavoriteOperationEnvelope(
                learnerIncarnation: "00000000-0000-4000-8000-000000000009",
                operations: [save, deletion], legacyUnresolved: [])
            XCTAssertNil(authorizeInbox(try XCTUnwrap(QualifiedFavoriteOperationCodec.encode(differentOwner)), origin: origin))
            for rawString in [
                "{\"profiles\":[{},{}]}",
                "{\"version\":1,\"profiles\":[{}]}",
                "{\"version\":3,\"favorites\":[]}",
                "{\"favorites\":[],\"favorites\":[]}",
                "{\"favorites\":[]} trailing",
            ] {
                XCTAssertNil(authorizeInbox(Data(rawString.utf8), origin: origin))
            }
            let context = ModelContext(container)
            let actual = try XCTUnwrap(context.fetch(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()).first)
            XCTAssertEqual(actual.payload, raw)
            // No v3 operation merged; materialized state still the initial save.
            let tip = try XCTUnwrap(context.fetch(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()).first)
            XCTAssertEqual(tip.tipOperationID, save.operationId)
            XCTAssertEqual(try counts(container), [1, 1, 1, 1])
        }
    }

    @MainActor
    func testExistingInconsistentDigestSourceConflictsWithoutOverwrite() throws {
        try urlFixture { url in
            let container = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(apply(save, in: container, register: true), .committed(tip: save.operationId, isSaved: true))
            let bytes = Data("{\"favorites\":[]}".utf8)
            let origin = inboxOrigin(container)
            // Explicit isolated corrupt fixture: same digest and bytes, wrong
            // source label. Actual capture must not upsert or add another record.
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let inconsistent = try XCTUnwrap(QualifiedFavoriteLegacyInboxRecord.make(
                learnerIncarnationUuid: scope.incarnation, source: .legacyV2, payload: bytes, receivedAtMs: 5))
            context.insert(inconsistent)
            try context.save()
            let permission = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
            XCTAssertEqual(retainInbox(bytes, authorization: permission, container: container, origin: origin), .refused)
            let current = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()).first)
            XCTAssertEqual(current.sourceKind, QualifiedFavoriteInboxSource.legacyV2.rawValue)
            XCTAssertEqual(current.payload, bytes)
            XCTAssertEqual(current.receivedAtMs, 5)
            XCTAssertEqual(try counts(container), [1, 1, 1, 1])
        }
    }

    @MainActor
    func testActualReadOnlyInboxSaveFailureNoAckOrPartialRetention() throws {
        try urlFixture { url in
            do {
                let initial = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
                XCTAssertEqual(apply(save, in: initial, register: true), .committed(tip: save.operationId, isSaved: true))
            }
            let bytes = Data("{\"favorites\":[]}".utf8)
            do {
                let readOnly = try open(url, schema: QualifiedFavoriteStoreSchema.additive, allowsSave: false)
                let origin = inboxOrigin(readOnly)
                let permission = try XCTUnwrap(authorizeInbox(bytes, origin: origin))
                XCTAssertEqual(retainInbox(bytes, authorization: permission, container: readOnly, origin: origin), .unconfirmed)
                XCTAssertEqual(retainInbox(bytes, authorization: permission, container: readOnly, origin: origin), .refused)
            }
            let reopened = try open(url, schema: QualifiedFavoriteStoreSchema.additive)
            XCTAssertEqual(try counts(reopened), [1, 1, 1, 0])
        }
    }

}
