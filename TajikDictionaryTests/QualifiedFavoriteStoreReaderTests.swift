import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class QualifiedFavoriteStoreReaderTests: XCTestCase {
    private let scope = QualifiedFavoriteStoreScope(profileIDBytes: Data("fixture-learner".utf8),
        profileCreatedAtMs: 42, incarnation: "00000000-0000-4000-8000-000000000001")

    private func id(_ index: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012lld", Int64(index))
    }

    private func operation(_ index: Int, kind: QualifiedFavoriteOperationKind = .save,
                           parent: Int? = nil, package: String = "a") -> QualifiedFavoriteOperation {
        .init(operationId: id(index), parentOperationId: parent.map { id($0) }, kind: kind,
              identity: .init(packageSha256: String(repeating: package, count: 64), entryId: 42,
                              rowFingerprint: String(repeating: "b", count: 64)),
              snapshot: .init(lang: "tg", headword: "китоб", preview: "book",
                              previewTarget: "en", addedAtMs: 123),
              occurredAtMs: 456)
    }

    private func slot(_ op: QualifiedFavoriteOperation) -> String {
        "\(scope.incarnation):\(op.identity.packageSha256):\(op.identity.entryId):\(op.identity.rowFingerprint)"
    }

    private func payload(_ op: QualifiedFavoriteOperation) throws -> Data {
        try XCTUnwrap(QualifiedFavoriteOperationCodec.encode(.init(
            learnerIncarnation: scope.incarnation, operations: [op], legacyUnresolved: [])))
    }

    private func addJournal(_ op: QualifiedFavoriteOperation, to context: ModelContext) throws {
        context.insert(QualifiedFavoriteJournalRecord(operationID: op.operationId,
            incarnation: scope.incarnation, payload: try payload(op)))
    }

    private func addTip(_ op: QualifiedFavoriteOperation, to context: ModelContext) throws {
        context.insert(QualifiedFavoriteMaterializedRecord(slotKey: slot(op), incarnation: scope.incarnation,
            tipOperationID: op.operationId, payload: try payload(op)))
    }

    private func register(_ context: ModelContext) {
        context.insert(QualifiedFavoriteLearnerRecord(profileIDBytes: scope.profileIDBytes,
            profileCreatedAtMs: scope.profileCreatedAtMs, incarnation: scope.incarnation))
    }

    private func fixture(_ run: (ModelContainer) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = QualifiedFavoriteStoreSchema.additive
        let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("read-fixture.store"),
                                        cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        try run(container)
    }

    private func context(_ container: ModelContainer) -> ModelContext {
        let result = ModelContext(container)
        result.autosaveEnabled = false
        return result
    }

    private func read(_ context: ModelContext, scope alternate: QualifiedFavoriteStoreScope? = nil,
                      authorize: () -> Bool = { true }) -> QualifiedFavoriteStoreReadSnapshot? {
        QualifiedFavoriteStoreReader.readAdmitted(owningContext: context, scope: alternate ?? scope,
                                                  authorize: authorize)
    }

    func testRawLegacyAndQualifiedSameNumericIdentityRemainSeparateAndDeleteStaysStored() throws {
        try fixture { container in
            let setup = context(container)
            register(setup)
            let date = Date(timeIntervalSince1970: 100)
            let raw = "cafe\u{0301}"
            setup.insert(FavoriteItem(entryId: 42, lang: "historical", headword: raw,
                                      preview: "old gloss", addedAt: date))
            setup.insert(FlashcardProgress(entryId: 42, lang: "old-code", headword: raw, preview: "old answer",
                repetitions: 7, intervalDays: 9, easeFactor: 2.3, nextReviewAt: date, masteryStage: 3,
                stabilityDays: 5.5, lapses: 2, lastReviewedAt: date, isKnownSkipped: true,
                difficulty: 6.5, vocabState: "LEGACY_UNKNOWN", recognitionReps: 1, productionReps: 2,
                contextReps: 3, listeningReps: 4, isSuspended: true, formReps: 5, collocationReps: 6,
                calibratedGuesses: 7, overconfidentErrors: 8))
            let first = operation(2)
            let second = operation(3, kind: .delete, parent: 2)
            let otherPackage = operation(4, package: "c")
            for op in [first, second, otherPackage] { try addJournal(op, to: setup) }
            try addTip(second, to: setup)
            try addTip(otherPackage, to: setup)
            let inbox = try XCTUnwrap(QualifiedFavoriteLegacyInboxRecord.make(learnerIncarnationUuid: scope.incarnation,
                source: .legacyV1, payload: Data([0, 255, 1]), receivedAtMs: nil))
            setup.insert(inbox)
            try setup.save()

            let mounted = context(container)
            let snapshot = try XCTUnwrap(read(mounted))
            XCTAssertEqual(snapshot.scope, scope)
            XCTAssertEqual(snapshot.legacyFavorites.count, 1)
            let favorite = try XCTUnwrap(snapshot.legacyFavorites.first)
            XCTAssertEqual(favorite.legacyEntryID, 42)
            XCTAssertEqual(favorite.lang, "historical")
            XCTAssertEqual(Array(favorite.headword.utf8), Array(raw.utf8))
            XCTAssertEqual(favorite.preview, "old gloss")
            XCTAssertEqual(favorite.addedAt, date)
            let card = try XCTUnwrap(snapshot.legacyCards.first)
            XCTAssertEqual(card.legacyEntryID, 42)
            XCTAssertEqual(card.lang, "old-code")
            XCTAssertEqual(Array(card.headword.utf8), Array(raw.utf8))
            XCTAssertEqual(card.preview, "old answer")
            XCTAssertEqual(card.vocabState, "LEGACY_UNKNOWN")
            XCTAssertEqual([card.repetitions, card.intervalDays, card.masteryStage, card.lapses,
                            card.recognitionReps, card.productionReps, card.contextReps, card.listeningReps,
                            card.formReps, card.collocationReps, card.calibratedGuesses, card.overconfidentErrors],
                           [7, 9, 3, 2, 1, 2, 3, 4, 5, 6, 7, 8])
            XCTAssertEqual(card.lastReviewedAt, date)
            XCTAssertEqual(card.nextReviewAt, date)
            XCTAssertEqual(card.easeFactor, 2.3)
            XCTAssertEqual(card.stabilityDays, 5.5)
            XCTAssertEqual(card.difficulty, 6.5)
            XCTAssertTrue(card.isKnownSkipped)
            XCTAssertTrue(card.isSuspended)
            XCTAssertEqual(snapshot.qualifiedSavedTips, [otherPackage])
            XCTAssertTrue(snapshot.hasUnresolvedInbox)
            XCTAssertFalse(mounted.hasChanges)
            let reopenedRead = context(container)
            XCTAssertEqual(try reopenedRead.fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>()), 3)
            XCTAssertEqual(try reopenedRead.fetchCount(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()), 2)
            XCTAssertEqual(try reopenedRead.fetchCount(FetchDescriptor<FavoriteItem>()), 1)
            XCTAssertEqual(try reopenedRead.fetchCount(FetchDescriptor<FlashcardProgress>()), 1)
            XCTAssertEqual(try reopenedRead.fetch(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()).first?.payload, Data([0, 255, 1]))
            XCTAssertTrue(try reopenedRead.fetch(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()).contains {
                $0.tipOperationID == second.operationId && $0.payload == (try? self.payload(second))
            })
        }
    }

    func testNoRegistrationOrWrongScopeDoesNotReturnEmptyOrCreateOwner() throws {
        try fixture { container in
            let mounted = context(container)
            XCTAssertNil(read(mounted))
            XCTAssertEqual(try mounted.fetchCount(FetchDescriptor<QualifiedFavoriteLearnerRecord>()), 0)
            register(mounted)
            try mounted.save()
            XCTAssertNil(read(mounted, scope: .init(profileIDBytes: Data("other".utf8),
                profileCreatedAtMs: 42, incarnation: scope.incarnation)))
            XCTAssertNil(read(mounted, scope: .init(profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: 43, incarnation: scope.incarnation)))
            XCTAssertNil(read(mounted, scope: .init(profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: 42, incarnation: id(9))))
            XCTAssertNotNil(read(mounted))
            XCTAssertFalse(mounted.hasChanges)
        }
    }

    func testDirtyMountedContextAndStaleReceiptNeverPublishOrSave() throws {
        try fixture { container in
            let setup = context(container)
            register(setup)
            try setup.save()
            let mounted = context(container)
            mounted.insert(FavoriteItem(entryId: 17, lang: "tg", headword: "unsaved", preview: "pending"))
            XCTAssertNil(read(mounted))
            XCTAssertTrue(mounted.hasChanges)
            XCTAssertEqual(try context(container).fetchCount(FetchDescriptor<FavoriteItem>()), 0)
            var checks = 0
            XCTAssertNil(read(context(container)) { checks += 1; return checks == 1 })
            XCTAssertEqual(checks, 2)
            XCTAssertNil(read(context(container)) { false })
        }
    }

    func testOrphanBranchAndIncorrectMaterializedTipFailClosed() throws {
        for variant in 0..<4 {
            try fixture { container in
                let setup = context(container)
                register(setup)
                let first = operation(2)
                let second = operation(3, kind: .delete, parent: 2)
                switch variant {
                case 0:
                    try addJournal(second, to: setup)
                    try addTip(second, to: setup)
                case 1:
                    try addJournal(first, to: setup)
                    try addJournal(second, to: setup)
                    try addJournal(operation(4, kind: .delete, parent: 2), to: setup)
                    try addTip(second, to: setup)
                case 2:
                    try addJournal(first, to: setup)
                    try addJournal(second, to: setup)
                    try addTip(first, to: setup)
                default:
                    try addJournal(first, to: setup)
                    setup.insert(QualifiedFavoriteMaterializedRecord(slotKey: slot(first),
                        incarnation: scope.incarnation, tipOperationID: first.operationId, payload: Data([1])))
                }
                try setup.save()
                let mounted = context(container)
                let count = try mounted.fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>())
                XCTAssertNil(read(mounted))
                XCTAssertFalse(mounted.hasChanges)
                XCTAssertEqual(try context(container).fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>()), count)
            }
        }
    }

    func testActualMountedCaptureDeniesUnregisteredFixtureContextAndModeEpochChanges() throws {
        try fixture { container in
            let mounted = context(container)
            register(mounted)
            try mounted.save()
            let suite = "QualifiedReader-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let previousLanguage = AppLanguage.current
            defer { AppLanguage.current = previousLanguage }
            let settings = SettingsStore(defaults: defaults)
            let profile = settings.activeProfile
            let supplied = SavedWordProfileOrigin(profileID: profile.id,
                activation: settings.savedWordActivation, containerID: ObjectIdentifier(container))
            XCTAssertNil(QualifiedFavoriteStoreReadFrame.capture(settings: settings, context: mounted,
                                                                 mountedOrigin: supplied))
            let syntheticOwner = QualifiedFavoriteMountedStoreOrigin(
                settingsID: ObjectIdentifier(settings), profileIDBytes: scope.profileIDBytes,
                profileCreatedAtMs: scope.profileCreatedAtMs, role: profile.kind.rawValue,
                activation: settings.savedWordActivation, contextID: ObjectIdentifier(mounted),
                containerID: ObjectIdentifier(container), dictionaryMode: settings.mode)
            let old = QualifiedFavoriteStoreReadFrame(owner: syntheticOwner,
                dictionaryModeActivation: settings.dictionaryModeActivation)
            let new = QualifiedFavoriteStoreReadFrame(owner: syntheticOwner, dictionaryModeActivation: UUID())
            XCTAssertNotEqual(old, new)
            XCTAssertNil(QualifiedFavoriteStoreReader.readMounted(settings: settings, context: mounted,
                mountedOrigin: supplied, expectedFrame: old, scope: scope))
            XCTAssertNil(settings.registeredModelContainerID(for: profile.id))
            XCTAssertFalse(mounted.hasChanges)
        }
    }

    func testForeignInboxIncarnationCannotAppearAsOwnUnresolvedPresence() throws {
        try fixture { container in
            let setup = context(container)
            register(setup)
            setup.insert(try XCTUnwrap(QualifiedFavoriteLegacyInboxRecord.make(learnerIncarnationUuid: id(9),
                source: .legacyV1, payload: Data([9]), receivedAtMs: nil)))
            try setup.save()
            XCTAssertNil(read(context(container)))
            XCTAssertEqual(try context(container).fetchCount(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()), 1)
        }
    }
}
