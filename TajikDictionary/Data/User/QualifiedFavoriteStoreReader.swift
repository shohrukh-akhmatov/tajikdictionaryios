import Foundation
import SwiftData

/// Read-only projection authority for one existing mounted learner/context.
/// The mode epoch retires even an away-and-back rendered request; the raw
/// saved data itself is not filtered by dictionary mode.
struct QualifiedFavoriteStoreReadFrame: Equatable {
    let owner: QualifiedFavoriteMountedStoreOrigin
    let dictionaryModeActivation: UUID

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?) -> Self? {
        guard let owner = QualifiedFavoriteMountedStoreOrigin.capture(
            settings: settings, context: context, mountedOrigin: mountedOrigin) else { return nil }
        return .init(owner: owner, dictionaryModeActivation: settings.dictionaryModeActivation)
    }
}

/// Stored original text and numeric provenance only. No current dictionary join.
struct QualifiedFavoriteLegacySavedValue {
    let legacyEntryID: Int64
    let lang: String
    let headword: String
    let preview: String
    let addedAt: Date

    init(_ row: FavoriteItem) {
        legacyEntryID = row.entryId
        lang = row.lang
        headword = row.headword
        preview = row.preview
        addedAt = row.addedAt
    }
}

/// Copy every original flashcard field, including unknown/raw vocabulary state.
struct QualifiedFavoriteLegacyCardValue {
    let legacyEntryID: Int64
    let lang: String
    let headword: String
    let preview: String
    let repetitions: Int
    let intervalDays: Int
    let easeFactor: Double
    let nextReviewAt: Date
    let masteryStage: Int
    let stabilityDays: Double
    let lapses: Int
    let lastReviewedAt: Date?
    let isKnownSkipped: Bool
    let difficulty: Double
    let vocabState: String
    let recognitionReps: Int
    let productionReps: Int
    let contextReps: Int
    let listeningReps: Int
    let isSuspended: Bool
    let formReps: Int
    let collocationReps: Int
    let calibratedGuesses: Int
    let overconfidentErrors: Int

    init(_ row: FlashcardProgress) {
        legacyEntryID = row.entryId
        lang = row.lang
        headword = row.headword
        preview = row.preview
        repetitions = row.repetitions
        intervalDays = row.intervalDays
        easeFactor = row.easeFactor
        nextReviewAt = row.nextReviewAt
        masteryStage = row.masteryStage
        stabilityDays = row.stabilityDays
        lapses = row.lapses
        lastReviewedAt = row.lastReviewedAt
        isKnownSkipped = row.isKnownSkipped
        difficulty = row.difficulty
        vocabState = row.vocabState
        recognitionReps = row.recognitionReps
        productionReps = row.productionReps
        contextReps = row.contextReps
        listeningReps = row.listeningReps
        isSuspended = row.isSuspended
        formReps = row.formReps
        collocationReps = row.collocationReps
        calibratedGuesses = row.calibratedGuesses
        overconfidentErrors = row.overconfidentErrors
    }
}

/// Separate projections. No inferred combined list, count, progress, backup,
/// migration, or permission to change either identity namespace.
struct QualifiedFavoriteStoreReadSnapshot {
    let scope: QualifiedFavoriteStoreScope
    let legacyFavorites: [QualifiedFavoriteLegacySavedValue]
    let legacyCards: [QualifiedFavoriteLegacyCardValue]
    let qualifiedSavedTips: [QualifiedFavoriteOperation]
    let hasUnresolvedInbox: Bool
}

@MainActor
enum QualifiedFavoriteStoreReader {
    // Fail unavailable rather than silently return a partial list.
    static let maxLegacyRows = 65_536
    private static let maxLegacyTextBytes = 64 * 1_024 * 1_024

    static func readMounted(settings: SettingsStore, context: ModelContext,
                            mountedOrigin: SavedWordProfileOrigin?,
                            expectedFrame: QualifiedFavoriteStoreReadFrame,
                            scope: QualifiedFavoriteStoreScope) -> QualifiedFavoriteStoreReadSnapshot? {
        guard expectedFrame.owner.profileIDBytes == scope.profileIDBytes,
              expectedFrame.owner.profileCreatedAtMs == scope.profileCreatedAtMs else { return nil }
        return readAdmitted(owningContext: context, scope: scope) {
            QualifiedFavoriteStoreReadFrame.capture(settings: settings, context: context,
                                                    mountedOrigin: mountedOrigin) == expectedFrame
        }
    }

    /// Internal fixture/adapter boundary; no live UI caller. The caller must
    /// provide real current mounted authority. No default allow or lazy open.
    static func readAdmitted(owningContext: ModelContext, scope: QualifiedFavoriteStoreScope,
                             authorize: () -> Bool) -> QualifiedFavoriteStoreReadSnapshot? {
        guard scopeValid(scope), !owningContext.hasChanges, authorize() else { return nil }
        let sibling = ModelContext(owningContext.container)
        sibling.autosaveEnabled = false
        do {
            var ownerQuery = FetchDescriptor<QualifiedFavoriteLearnerRecord>()
            ownerQuery.fetchLimit = 2
            let owners = try sibling.fetch(ownerQuery)
            guard owners.count == 1, let owner = owners.first, owner.slot == 1,
                  owner.profileIDBytes == scope.profileIDBytes,
                  owner.profileCreatedAtMs == scope.profileCreatedAtMs,
                  owner.incarnation == scope.incarnation else { return nil }

            // Presence only: do not load, decode, disclose or claim the raw
            // inbox is imported. Any foreign incarnation makes this view unsafe.
            let incarnation = scope.incarnation
            let otherInbox = FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>(
                predicate: #Predicate { $0.learnerIncarnationUuid != incarnation })
            guard try sibling.fetchCount(otherInbox) == 0 else { return nil }
            let hasInbox = try sibling.fetchCount(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()) > 0

            var journalQuery = FetchDescriptor<QualifiedFavoriteJournalRecord>()
            journalQuery.fetchLimit = QualifiedFavoriteOperationCodec.maxOperations + 1
            var tipQuery = FetchDescriptor<QualifiedFavoriteMaterializedRecord>()
            tipQuery.fetchLimit = QualifiedFavoriteOperationCodec.maxOperations + 1
            let journal = try sibling.fetch(journalQuery)
            let tips = try sibling.fetch(tipQuery)
            guard let saved = verifiedSavedTips(journal: journal, tips: tips, scope: scope) else { return nil }

            var favoritesQuery = FetchDescriptor<FavoriteItem>(sortBy: [SortDescriptor(\.entryId)])
            favoritesQuery.fetchLimit = maxLegacyRows + 1
            var cardQuery = FetchDescriptor<FlashcardProgress>(sortBy: [SortDescriptor(\.entryId)])
            cardQuery.fetchLimit = maxLegacyRows + 1
            let favorites = try sibling.fetch(favoritesQuery)
            let cards = try sibling.fetch(cardQuery)
            guard favorites.count <= maxLegacyRows, cards.count <= maxLegacyRows else { return nil }
            var remainingBytes = maxLegacyTextBytes
            func admitRaw(_ strings: [String]) -> Bool {
                for value in strings {
                    let size = value.utf8.count
                    guard size <= remainingBytes else { return false }
                    remainingBytes -= size
                }
                return true
            }
            guard favorites.allSatisfy({ admitRaw([$0.lang, $0.headword, $0.preview]) }),
                  cards.allSatisfy({ admitRaw([$0.lang, $0.headword, $0.preview, $0.vocabState]) })
            else { return nil }

            let snapshot = QualifiedFavoriteStoreReadSnapshot(
                scope: scope, legacyFavorites: favorites.map(QualifiedFavoriteLegacySavedValue.init),
                legacyCards: cards.map(QualifiedFavoriteLegacyCardValue.init),
                qualifiedSavedTips: saved, hasUnresolvedInbox: hasInbox)
            guard !sibling.hasChanges, !owningContext.hasChanges, authorize() else { return nil }
            return snapshot
        } catch {
            return nil
        }
    }

    private static func scopeValid(_ scope: QualifiedFavoriteStoreScope) -> Bool {
        guard !scope.profileIDBytes.isEmpty, scope.profileIDBytes.count <= 256,
              let raw = String(data: scope.profileIDBytes, encoding: .utf8),
              Data(raw.utf8) == scope.profileIDBytes, !raw.utf8.contains(0) else { return false }
        return scope.profileCreatedAtMs >= 0 &&
            scope.profileCreatedAtMs <= QualifiedFavoriteOperationCodec.maxInteger &&
            QualifiedFavoriteOperationCodec.canonicalUUID(scope.incarnation)
    }

    private static func slotKey(_ scope: QualifiedFavoriteStoreScope,
                                _ identity: QualifiedFavoriteOperationIdentity) -> String {
        "\(scope.incarnation):\(identity.packageSha256):\(identity.entryId):\(identity.rowFingerprint)"
    }

    private static func verifiedSavedTips(journal: [QualifiedFavoriteJournalRecord],
                                          tips: [QualifiedFavoriteMaterializedRecord],
                                          scope: QualifiedFavoriteStoreScope) -> [QualifiedFavoriteOperation]? {
        let codecLimit = QualifiedFavoriteOperationCodec.maxOperations
        guard journal.count <= codecLimit, tips.count <= codecLimit else { return nil }
        // One canonical envelope per journal row includes repeated framing.
        // Cap that framing overhead as well as the full aggregate codec budget.
        var remaining = QualifiedFavoriteOperationCodec.maxEncodedBytes + codecLimit * 256
        var byID: [String: QualifiedFavoriteOperation] = [:]
        var rawByID: [String: Data] = [:]
        var operations: [QualifiedFavoriteOperation] = []
        for row in journal {
            guard row.incarnation == scope.incarnation,
                  row.payload.count <= remaining,
                  let envelope = QualifiedFavoriteOperationCodec.decode(row.payload),
                  envelope.learnerIncarnation == scope.incarnation,
                  envelope.legacyUnresolved.isEmpty, envelope.operations.count == 1,
                  let op = envelope.operations.first,
                  op.operationId == row.operationID, byID[op.operationId] == nil,
                  QualifiedFavoriteOperationCodec.encode(envelope) == row.payload else { return nil }
            remaining -= row.payload.count
            byID[op.operationId] = op
            rawByID[op.operationId] = row.payload
            operations.append(op)
        }
        // Reuse the existing actual codec for strict known edge checks,
        // canonical snapshots, cycle validation and aggregate size.
        guard QualifiedFavoriteOperationCodec.encode(.init(
            learnerIncarnation: scope.incarnation, operations: operations,
            legacyUnresolved: [])) != nil else { return nil }

        var parents = Set<String>()
        for op in operations {
            if let parent = op.parentOperationId {
                guard byID[parent] != nil, parents.insert(parent).inserted else { return nil }
            }
        }
        let terminals = operations.filter { !parents.contains($0.operationId) }
        // One terminal per identity (no branching or duplicate independent roots).
        var terminalBySlot: [String: QualifiedFavoriteOperation] = [:]
        for op in terminals {
            let key = slotKey(scope, op.identity)
            guard terminalBySlot.updateValue(op, forKey: key) == nil else { return nil }
        }
        guard terminalBySlot.count == tips.count else { return nil }
        var seenSlots = Set<String>()
        for tip in tips {
            guard tip.incarnation == scope.incarnation,
                  seenSlots.insert(tip.slotKey).inserted,
                  let terminal = terminalBySlot[tip.slotKey],
                  terminal.operationId == tip.tipOperationID,
                  rawByID[terminal.operationId] == tip.payload else { return nil }
        }
        // Deletion tips stay stored and validated, never a visible saved row.
        return terminals.filter { $0.kind == .save }.sorted {
            $0.operationId < $1.operationId
        }
    }
}
