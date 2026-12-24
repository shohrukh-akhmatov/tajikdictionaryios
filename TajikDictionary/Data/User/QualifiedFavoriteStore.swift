import CryptoKit
import Foundation
import SwiftData

// Private additive schema candidate. No production container registration or
// application caller until the legacy writer, store-path and restore fences are
// independently accepted. The original models and their fields stay unchanged.
enum QualifiedFavoriteStoreSchema {
    static var legacy: Schema {
        Schema([
            FavoriteItem.self, HistoryItem.self, FlashcardProgress.self, DailyStudyLog.self,
            WeeklyChallengeRecord.self, LeaderboardPeerEntry.self, CoinTransactionRecord.self,
            WeeklyHabitRecord.self, GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            ErrorEventRecord.self, ReaderDocumentRecord.self, MediaLessonProgressRecord.self,
            ChunkCardRecord.self, GradedStoryProgressRecord.self,
        ])
    }

    static var additive: Schema {
        Schema([
            FavoriteItem.self, HistoryItem.self, FlashcardProgress.self, DailyStudyLog.self,
            WeeklyChallengeRecord.self, LeaderboardPeerEntry.self, CoinTransactionRecord.self,
            WeeklyHabitRecord.self, GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            ErrorEventRecord.self, ReaderDocumentRecord.self, MediaLessonProgressRecord.self,
            ChunkCardRecord.self, GradedStoryProgressRecord.self,
            QualifiedFavoriteLearnerRecord.self, QualifiedFavoriteJournalRecord.self,
            QualifiedFavoriteMaterializedRecord.self, QualifiedFavoriteLegacyInboxRecord.self,
        ])
    }
}

/// At most one explicit learner-incarnation registration in the original store.
/// Raw profile ID bytes are authority, not linguistic String equality.
@Model
final class QualifiedFavoriteLearnerRecord {
    @Attribute(.unique) var slot: Int
    var profileIDBytes: Data
    var profileCreatedAtMs: Int64
    var incarnation: String

    init(profileIDBytes: Data, profileCreatedAtMs: Int64, incarnation: String) {
        self.slot = 1
        self.profileIDBytes = profileIDBytes
        self.profileCreatedAtMs = profileCreatedAtMs
        self.incarnation = incarnation
    }
}

/// Append-only operation. The canonical single-operation v3 envelope retains
/// every raw snapshot byte, parent, clock and identity; no inferred sense.
@Model
final class QualifiedFavoriteJournalRecord {
    @Attribute(.unique) var operationID: String
    var incarnation: String
    var payload: Data

    init(operationID: String, incarnation: String, payload: Data) {
        self.operationID = operationID
        self.incarnation = incarnation
        self.payload = payload
    }
}

/// One exact qualified tip, including delete tombstones and original snapshot.
/// Never materialized into the old numeric FavoriteItem primary key.
@Model
final class QualifiedFavoriteMaterializedRecord {
    @Attribute(.unique) var slotKey: String
    var incarnation: String
    var tipOperationID: String
    var payload: Data

    init(slotKey: String, incarnation: String, tipOperationID: String, payload: Data) {
        self.slotKey = slotKey
        self.incarnation = incarnation
        self.tipOperationID = tipOperationID
        self.payload = payload
    }
}

enum QualifiedFavoriteInboxSource: String {
    case legacyList = "legacy_list"
    case legacySingleUnversioned = "legacy_single_unversioned"
    case legacyProfilesUnversioned = "legacy_profiles_unversioned"
    case legacyV1 = "legacy_v1"
    case legacyV2 = "legacy_v2"
    case legacyProfileV1 = "legacy_profile_v1"
    case qualifiedV3Unresolved = "qualified_v3_unresolved"
}

/// Future explicit same-owner import inbox. Raw bytes remain immutable; digest
/// is a lookup key, not proof of equality. Only explicit custody may retain
/// it; no import or restore is wired.
@Model
final class QualifiedFavoriteLegacyInboxRecord {
    @Attribute(.unique) var slotKey: String
    var learnerIncarnationUuid: String
    var payloadSha256: String
    var sourceKind: String
    var byteLength: Int
    var payload: Data
    var receivedAtMs: Int64?

    private init(learnerIncarnationUuid: String, payloadSha256: String, sourceKind: String,
                 payload: Data, receivedAtMs: Int64?) {
        self.slotKey = "\(learnerIncarnationUuid):\(payloadSha256):\(sourceKind)"
        self.learnerIncarnationUuid = learnerIncarnationUuid
        self.payloadSha256 = payloadSha256
        self.sourceKind = sourceKind
        self.byteLength = payload.count
        self.payload = payload
        self.receivedAtMs = receivedAtMs
    }

    // Classification and exact same-owner authority are separate prerequisites;
    // this factory does not admit a legacy payload for import.
    static func make(learnerIncarnationUuid: String, source: QualifiedFavoriteInboxSource,
                     payload: Data, receivedAtMs: Int64?) -> QualifiedFavoriteLegacyInboxRecord? {
        guard QualifiedFavoriteOperationCodec.canonicalUUID(learnerIncarnationUuid),
              !payload.isEmpty, payload.count <= QualifiedFavoriteOperationCodec.maxEncodedBytes,
              receivedAtMs.map({ $0 >= 0 && $0 <= QualifiedFavoriteOperationCodec.maxInteger }) ?? true
        else { return nil }
        let digest = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: payload))
        return .init(learnerIncarnationUuid: learnerIncarnationUuid, payloadSha256: digest,
                     sourceKind: source.rawValue, payload: payload, receivedAtMs: receivedAtMs)
    }
}

// Storage-boundary inputs only. The future registered learner adapter must
// authenticate the original mounted container and current profile activation,
// including same-ID restore, before supplying these inputs. No UI, legacy
// import or package proof producer is wired by this candidate.
struct QualifiedFavoriteStoreScope: Equatable {
    let profileIDBytes: Data
    let profileCreatedAtMs: Int64
    let incarnation: String
}

struct QualifiedFavoriteStoreSelection {
    let identity: QualifiedFavoriteOperationIdentity
    let lang: String
    let headword: String
    let preview: String
    let previewTarget: String

    func matches(_ operation: QualifiedFavoriteOperation) -> Bool {
        identity == operation.identity && lang == operation.snapshot.lang &&
            headword.utf8.elementsEqual(operation.snapshot.headword.utf8) &&
            preview.utf8.elementsEqual(operation.snapshot.preview.utf8) &&
            previewTarget == operation.snapshot.previewTarget
    }
}

/// Rendered learner authority, including the actual mounted context and
/// registered container. Raw profile IDs are compared byte-exactly.
struct QualifiedFavoriteMountedStoreOrigin: Equatable {
    let settingsID: ObjectIdentifier
    let profileIDBytes: Data
    let profileCreatedAtMs: Int64
    let role: String
    let activation: UUID
    let contextID: ObjectIdentifier
    let containerID: ObjectIdentifier
    let dictionaryMode: DictionaryMode

    @MainActor
    static func capture(settings: SettingsStore, context: ModelContext,
                        mountedOrigin: SavedWordProfileOrigin?) -> Self? {
        let rawID = settings.activeProfileId
        let bytes = Data(rawID.utf8)
        guard let mountedOrigin, Data(mountedOrigin.profileID.utf8) == bytes,
              mountedOrigin.isCurrent(settings: settings, context: context),
              settings.registeredModelContainerID(for: rawID) == ObjectIdentifier(context.container)
        else { return nil }
        let matching = settings.profiles.filter { Data($0.id.utf8) == bytes }
        guard matching.count == 1, let profile = matching.first,
              Data(settings.activeProfile.id.utf8) == bytes else { return nil }
        // The existing non-default store path sanitizes profile IDs. Refuse
        // any ambiguous/unsafe current registry rather than guessing ownership.
        // Previously deleted path aliases remain a separate migration HOLD.
        var allIDs = Set<Data>()
        for registered in settings.profiles {
            guard !registered.id.isEmpty, allIDs.insert(Data(registered.id.utf8)).inserted,
                  registered.id.utf8.allSatisfy({
                      (48...57).contains($0) || (65...90).contains($0) ||
                      (97...122).contains($0) || $0 == 45 || $0 == 95
                  }) else { return nil }
        }
        return .init(settingsID: ObjectIdentifier(settings), profileIDBytes: bytes,
            profileCreatedAtMs: profile.createdAtMs, role: profile.kind.rawValue,
            activation: settings.savedWordActivation, contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(context.container), dictionaryMode: settings.mode)
    }
}

/// A future UI may issue this only after deliberate confirmation of custody
/// of these exact bytes for this exact current registered learner. This is
/// NOT proof of the original legacy file's owner, nor permission to import it.
/// The receipt is one-use even on denial or an unconfirmed save.
@MainActor
final class QualifiedFavoriteInboxCaptureAuthorization {
    fileprivate let scope: QualifiedFavoriteStoreScope
    fileprivate let origin: QualifiedFavoriteMountedStoreOrigin
    fileprivate let original: Data
    fileprivate let source: QualifiedFavoriteInboxSource
    fileprivate let digest: String
    private var unused = true

    fileprivate init(scope: QualifiedFavoriteStoreScope, origin: QualifiedFavoriteMountedStoreOrigin,
                     original: Data, source: QualifiedFavoriteInboxSource, digest: String) {
        self.scope = scope
        self.origin = origin
        self.original = original
        self.source = source
        self.digest = digest
    }

    fileprivate func retire() { unused = false }

    fileprivate func consume(scope: QualifiedFavoriteStoreScope,
                             origin: QualifiedFavoriteMountedStoreOrigin, bytes: Data) -> Bool {
        guard unused else { return false }
        unused = false
        return self.scope == scope && self.origin == origin && original == bytes
    }
}

enum QualifiedFavoriteInboxCaptureResult: Equatable {
    case retained(digest: String, source: QualifiedFavoriteInboxSource)
    case alreadyRetained(digest: String, source: QualifiedFavoriteInboxSource)
    case refused
    case unconfirmed
}

enum QualifiedFavoriteStoreResult: Equatable {
    // An historical replay is not a new save or a change in current state.
    case committed(tip: String, isSaved: Bool)
    case alreadyCommitted(tip: String, isSaved: Bool)
    case refused
    case unconfirmed
}

@MainActor
enum QualifiedFavoriteStoreWriter {
    private static func slotKey(_ scope: QualifiedFavoriteStoreScope,
                                _ identity: QualifiedFavoriteOperationIdentity) -> String {
        "\(scope.incarnation):\(identity.packageSha256):\(identity.entryId):\(identity.rowFingerprint)"
    }

    private static func singlePayload(_ op: QualifiedFavoriteOperation, scope: QualifiedFavoriteStoreScope) -> Data? {
        QualifiedFavoriteOperationCodec.encode(.init(learnerIncarnation: scope.incarnation,
                                                     operations: [op], legacyUnresolved: []))
    }

    private static func operation(_ payload: Data, scope: QualifiedFavoriteStoreScope) -> QualifiedFavoriteOperation? {
        guard let envelope = QualifiedFavoriteOperationCodec.decode(payload),
              envelope.learnerIncarnation == scope.incarnation, envelope.legacyUnresolved.isEmpty,
              envelope.operations.count == 1, let op = envelope.operations.first,
              singlePayload(op, scope: scope) == payload else { return nil }
        return op
    }

    private static func matches(_ record: QualifiedFavoriteLearnerRecord, scope: QualifiedFavoriteStoreScope) -> Bool {
        record.slot == 1 && record.profileIDBytes == scope.profileIDBytes &&
            record.profileCreatedAtMs == scope.profileCreatedAtMs && record.incarnation == scope.incarnation
    }

    private static func scopeValid(_ scope: QualifiedFavoriteStoreScope) -> Bool {
        guard !scope.profileIDBytes.isEmpty, scope.profileIDBytes.count <= 256,
              let raw = String(data: scope.profileIDBytes, encoding: .utf8),
              !raw.utf8.contains(0), Data(raw.utf8) == scope.profileIDBytes else { return false }
        return scope.profileCreatedAtMs >= 0 &&
            scope.profileCreatedAtMs <= QualifiedFavoriteOperationCodec.maxInteger &&
            QualifiedFavoriteOperationCodec.canonicalUUID(scope.incarnation)
    }

    /// Classify exact original bytes once, without using legacy decoder,
    /// inferring historical ownership, applying tombstones, or merging v3.
    /// The actual confirmation UI is a separate held prerequisite; this
    /// factory must only be invoked after that owner-specific confirmation.
    static func authorizeExplicitRawCustody(
        scope: QualifiedFavoriteStoreScope, expectedOrigin: QualifiedFavoriteMountedStoreOrigin,
        original: Data
    ) -> QualifiedFavoriteInboxCaptureAuthorization? {
        guard scopeValid(scope), expectedOrigin.profileIDBytes == scope.profileIDBytes,
              expectedOrigin.profileCreatedAtMs == scope.profileCreatedAtMs,
              !original.isEmpty, original.count <= QualifiedFavoriteOperationCodec.maxEncodedBytes
        else { return nil }
        let source: QualifiedFavoriteInboxSource
        switch FavoritesBackupImportPreflight.inspect(original) {
        case .refused:
            return nil
        case .qualified(let envelope, let retained):
            guard retained == original, envelope.learnerIncarnation == scope.incarnation else { return nil }
            source = .qualifiedV3Unresolved
        case .legacyUnresolved(let kind, let retained):
            guard retained == original else { return nil }
            switch kind {
            case .favoritesArray:
                source = .legacyList
            case .singleV1V2(let version):
                switch version {
                case .absent: source = .legacySingleUnversioned
                case .v1: source = .legacyV1
                case .v2: source = .legacyV2
                }
            case .profilesV1:
                // A whole profile envelope might contain multiple learners.
                // Keep it external, even if its shape claims one profile.
                // No split/re-encoding or assignment to this one learner.
                return nil
            }
        }
        return .init(scope: scope, origin: expectedOrigin, original: original, source: source,
                     digest: FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: original)))
    }

    /// The future mounted caller must re-admit the original registered profile
    /// immediately before capture. No import, Settings write or UI is activated.
    static func retainLegacyBackupMounted(
        settings: SettingsStore, context: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
        expectedOrigin: QualifiedFavoriteMountedStoreOrigin, scope: QualifiedFavoriteStoreScope,
        original: Data, authorization: QualifiedFavoriteInboxCaptureAuthorization, receivedAtMs: Int64?
    ) -> QualifiedFavoriteInboxCaptureResult {
        guard QualifiedFavoriteMountedStoreOrigin.capture(settings: settings, context: context,
                    mountedOrigin: mountedOrigin) == expectedOrigin, !context.hasChanges else {
            authorization.retire()
            return .refused
        }
        return retainLegacyBackup(container: context.container, scope: scope, expectedOrigin: expectedOrigin,
            original: original, authorization: authorization, receivedAtMs: receivedAtMs)
    }

    /// Actual lower-level same-store opaque custody transaction, also used by
    /// the isolated file-backed tests. Existing incarnation only: no bootstrap
    /// or remint on a backup. All mutable reads/writes on one fresh sibling;
    /// no legacy model, journal, tip or defaults mutation. Original external
    /// file is never deleted, rewritten or taken as ownership authority.
    static func retainLegacyBackup(
        container: ModelContainer, scope: QualifiedFavoriteStoreScope,
        expectedOrigin: QualifiedFavoriteMountedStoreOrigin,
        original: Data, authorization: QualifiedFavoriteInboxCaptureAuthorization, receivedAtMs: Int64?
    ) -> QualifiedFavoriteInboxCaptureResult {
        // Consume even if the owner/store/bytes are no longer valid.
        guard authorization.consume(scope: scope, origin: expectedOrigin, bytes: original),
              scopeValid(scope), expectedOrigin.containerID == ObjectIdentifier(container),
              expectedOrigin.profileIDBytes == scope.profileIDBytes,
              expectedOrigin.profileCreatedAtMs == scope.profileCreatedAtMs,
              let record = QualifiedFavoriteLegacyInboxRecord.make(
                  learnerIncarnationUuid: scope.incarnation, source: authorization.source,
                  payload: original, receivedAtMs: receivedAtMs),
              record.payloadSha256 == authorization.digest else { return .refused }

        let context = ModelContext(container)
        context.autosaveEnabled = false
        var didAttemptSave = false
        let digest = record.payloadSha256
        let key = record.slotKey
        let ownerIncarnation = scope.incarnation
        let source = authorization.source
        func matchesRaw(_ existing: QualifiedFavoriteLegacyInboxRecord) -> Bool {
            existing.slotKey == key && existing.learnerIncarnationUuid == ownerIncarnation &&
                existing.payloadSha256 == digest && existing.sourceKind == source.rawValue &&
                existing.byteLength == original.count && existing.payload == original
        }
        do {
            var ownerQuery = FetchDescriptor<QualifiedFavoriteLearnerRecord>()
            ownerQuery.fetchLimit = 2
            let owners = try context.fetch(ownerQuery)
            guard owners.count == 1, let owner = owners.first, matches(owner, scope: scope) else {
                return .refused
            }
            var foreignQuery = FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>(
                predicate: #Predicate { $0.learnerIncarnationUuid != ownerIncarnation }
            )
            foreignQuery.fetchLimit = 1
            guard try context.fetch(foreignQuery).isEmpty else { return .refused }
            // A same digest with a different source/key/bytes is inconsistent,
            // not a second record or permission to overwrite a unique key.
            var existingQuery = FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>(
                predicate: #Predicate { $0.payloadSha256 == digest || $0.slotKey == key }
            )
            existingQuery.fetchLimit = 2
            let existing = try context.fetch(existingQuery)
            if !existing.isEmpty {
                guard existing.count == 1, let old = existing.first, matchesRaw(old) else { return .refused }
                return .alreadyRetained(digest: digest, source: source)
            }
            context.insert(record)
            didAttemptSave = true
            try context.save()

            let readback = ModelContext(container)
            readback.autosaveEnabled = false
            let confirmedOwners = try readback.fetch(ownerQuery)
            let confirmed = try readback.fetch(existingQuery)
            guard confirmedOwners.count == 1, let confirmedOwner = confirmedOwners.first,
                  matches(confirmedOwner, scope: scope), confirmed.count == 1,
                  let committed = confirmed.first, matchesRaw(committed),
                  committed.receivedAtMs == receivedAtMs else { return .unconfirmed }
            return .retained(digest: digest, source: source)
        } catch {
            // A thrown save or failed readback has unknown commit outcome.
            // No automatic retry or false ACK; reopen and explicitly reconcile
            // these exact bytes. Roll back only this sibling context.
            context.rollback()
            return didAttemptSave ? .unconfirmed : .refused
        }
    }

    /// Event-time mounted owner re-admission. No live caller yet: actual
    /// immutable package/snapshot proof and strict legacy defaults evidence
    /// must be wired before exposing this path.
    static func applyMounted(
        settings: SettingsStore, context: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
        expectedOrigin: QualifiedFavoriteMountedStoreOrigin, scope: QualifiedFavoriteStoreScope,
        allowFirstRegistration: Bool, selection: QualifiedFavoriteStoreSelection,
        legacyTombstoneIDs: Set<Int64>?, operation: QualifiedFavoriteOperation
    ) -> QualifiedFavoriteStoreResult {
        guard QualifiedFavoriteMountedStoreOrigin.capture(settings: settings, context: context,
                    mountedOrigin: mountedOrigin) == expectedOrigin,
              expectedOrigin.profileIDBytes == scope.profileIDBytes,
              expectedOrigin.profileCreatedAtMs == scope.profileCreatedAtMs,
              !context.hasChanges else { return .refused }
        return apply(container: context.container, scope: scope,
            allowFirstRegistration: allowFirstRegistration, selection: selection,
            legacyTombstoneIDs: legacyTombstoneIDs, operation: operation)
    }

    /// One explicit local operation against an already admitted exact store and
    /// package/snapshot selection. Never used by legacy imports. Unresolved
    /// legacy tombstone evidence (nil) denies; numeric tombstones are never used
    /// to delete a qualified or original row. Registration is explicit, not an
    /// automatic migration: absence alone never grants permission to initialize.
    ///
    /// All mutable reads and writes are on one fresh sibling, synchronous main
    /// actor; no suspension before save. Callers must fence every other writer
    /// and restore path before wiring this lower-level transaction.
    static func apply(
        container: ModelContainer, scope: QualifiedFavoriteStoreScope,
        allowFirstRegistration: Bool, selection: QualifiedFavoriteStoreSelection,
        legacyTombstoneIDs: Set<Int64>?, operation proposed: QualifiedFavoriteOperation
    ) -> QualifiedFavoriteStoreResult {
        guard scopeValid(scope), selection.matches(proposed),
              let legacyTombstoneIDs, !legacyTombstoneIDs.contains(proposed.identity.entryId),
              let proposedPayload = singlePayload(proposed, scope: scope) else { return .refused }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var didAttemptSave = false
        do {
            var ownerQuery = FetchDescriptor<QualifiedFavoriteLearnerRecord>()
            ownerQuery.fetchLimit = 2
            var journalQuery = FetchDescriptor<QualifiedFavoriteJournalRecord>()
            journalQuery.fetchLimit = QualifiedFavoriteOperationCodec.maxOperations + 1
            var tipQuery = FetchDescriptor<QualifiedFavoriteMaterializedRecord>()
            tipQuery.fetchLimit = QualifiedFavoriteOperationCodec.maxOperations + 1
            var inboxQuery = FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()
            inboxQuery.fetchLimit = 1
            let owners = try context.fetch(ownerQuery)
            let journalRows = try context.fetch(journalQuery)
            let tips = try context.fetch(tipQuery)
            // An unresolved raw import may describe any target. No destructive
            // or inferred merge is admitted while this ambiguity remains.
            guard try context.fetch(inboxQuery).isEmpty else { return .refused }
            guard owners.count <= 1,
                  journalRows.count <= QualifiedFavoriteOperationCodec.maxOperations,
                  tips.count <= QualifiedFavoriteOperationCodec.maxOperations else { return .refused }
            if let owner = owners.first {
                guard matches(owner, scope: scope) else { return .refused }
            } else {
                guard allowFirstRegistration, journalRows.isEmpty, tips.isEmpty,
                      proposed.kind == .save, proposed.parentOperationId == nil else { return .refused }
            }

            // A preexisting numeric favorite is unresolved, even if visible
            // strings happen to match the current package. Never backfill it.
            let entryID = proposed.identity.entryId
            let legacy = try context.fetch(FetchDescriptor<FavoriteItem>(
                predicate: #Predicate { $0.entryId == entryID }
            ))
            guard legacy.isEmpty else { return .refused }

            var byID: [String: QualifiedFavoriteOperation] = [:]
            var localOperations: [QualifiedFavoriteOperation] = []
            for row in journalRows.sorted(by: { $0.operationID < $1.operationID }) {
                guard row.incarnation == scope.incarnation,
                      let decoded = operation(row.payload, scope: scope),
                      decoded.operationId == row.operationID,
                      byID[decoded.operationId] == nil else { return .refused }
                byID[decoded.operationId] = decoded
                localOperations.append(decoded)
            }
            // Verify the materialization belongs to the stored journal and that
            // two stored records cannot purport to own the same qualified slot.
            var seenSlots = Set<String>()
            var tipBySlot: [String: QualifiedFavoriteMaterializedRecord] = [:]
            for tip in tips {
                guard tip.incarnation == scope.incarnation, seenSlots.insert(tip.slotKey).inserted,
                      let decoded = operation(tip.payload, scope: scope),
                      decoded.operationId == tip.tipOperationID, byID[decoded.operationId] == decoded,
                      tip.slotKey == slotKey(scope, decoded.identity) else { return .refused }
                tipBySlot[tip.slotKey] = tip
            }
            // A committed local journal must have complete parents and exactly
            // one materialized terminal per identity. An orphan/branch or lost
            // projection is not repaired silently, even for another target.
            var nonTerminals = Set<String>()
            for op in localOperations {
                if let parent = op.parentOperationId {
                    guard byID[parent] != nil else { return .refused }
                    nonTerminals.insert(parent)
                }
            }
            let terminals = localOperations.filter { !nonTerminals.contains($0.operationId) }
            guard terminals.count == tips.count,
                  terminals.allSatisfy({ tipBySlot[slotKey(scope, $0.identity)]?.tipOperationID == $0.operationId })
            else { return .refused }
            let key = slotKey(scope, proposed.identity)
            let existingTip = tipBySlot[key]
            let evidence: QualifiedFavoriteLocalEvidence
            if let tip = existingTip, let decoded = byID[tip.tipOperationID] {
                evidence = .knownTip(operationId: decoded.operationId,
                                     liveSnapshot: decoded.kind == .save ? decoded.snapshot : nil)
            } else {
                evidence = .provenEmpty
            }
            let local = QualifiedFavoriteOperationEnvelope(learnerIncarnation: scope.incarnation,
                                                           operations: localOperations, legacyUnresolved: [])
            let incoming = QualifiedFavoriteOperationEnvelope(learnerIncarnation: scope.incarnation,
                                                              operations: [proposed], legacyUnresolved: [])
            switch QualifiedFavoriteMergePlanner.plan(local: local, incoming: incoming,
                    expectedLearner: scope.incarnation, currentIdentity: proposed.identity, evidence: evidence) {
            case .unresolved:
                return .refused
            case .noChange:
                guard byID[proposed.operationId] == proposed,
                      let tip = existingTip, let decoded = byID[tip.tipOperationID] else { return .refused }
                return .alreadyCommitted(tip: decoded.operationId, isSaved: decoded.kind == .save)
            case .proposeDescendant(let chain):
                // This local transaction writes exactly the proposed new op,
                // not another target, a divergent import, or a discarded tip.
                guard chain.last == proposed, byID[proposed.operationId] == nil,
                      chain.count == localOperations.filter({ $0.identity == proposed.identity }).count + 1
                else { return .refused }
            }

            if owners.isEmpty {
                context.insert(QualifiedFavoriteLearnerRecord(profileIDBytes: scope.profileIDBytes,
                    profileCreatedAtMs: scope.profileCreatedAtMs, incarnation: scope.incarnation))
            }
            context.insert(QualifiedFavoriteJournalRecord(operationID: proposed.operationId,
                incarnation: scope.incarnation, payload: proposedPayload))
            if let tip = existingTip {
                tip.tipOperationID = proposed.operationId
                tip.payload = proposedPayload
            } else {
                context.insert(QualifiedFavoriteMaterializedRecord(slotKey: key, incarnation: scope.incarnation,
                    tipOperationID: proposed.operationId, payload: proposedPayload))
            }
            didAttemptSave = true
            try context.save()
            // The actual throwing save is the sole commit boundary. Verify the
            // receipt and materialized tip in a fresh sibling before positive ACK.
            let readback = ModelContext(container)
            readback.autosaveEnabled = false
            let ownerRows = try readback.fetch(FetchDescriptor<QualifiedFavoriteLearnerRecord>())
            let opID = proposed.operationId
            let committedOps = try readback.fetch(FetchDescriptor<QualifiedFavoriteJournalRecord>(
                predicate: #Predicate { $0.operationID == opID }
            ))
            let committedTips = try readback.fetch(FetchDescriptor<QualifiedFavoriteMaterializedRecord>(
                predicate: #Predicate { $0.slotKey == key }
            ))
            guard ownerRows.count == 1, let owner = ownerRows.first, matches(owner, scope: scope),
                  committedOps.count == 1, committedOps.first?.incarnation == scope.incarnation,
                  committedOps.first?.payload == proposedPayload,
                  committedTips.count == 1, committedTips.first?.incarnation == scope.incarnation,
                  committedTips.first?.tipOperationID == opID,
                  committedTips.first?.payload == proposedPayload else { return .unconfirmed }
            return .committed(tip: opID, isSaved: proposed.kind == .save)
        } catch {
            // Never roll back the caller's mounted context; a throwing save
            // may have uncertain outcome. Require reopen/exact replay, not retry
            // with a fresh operation ID or false saved/removed feedback.
            context.rollback()
            return didAttemptSave ? .unconfirmed : .refused
        }
    }
}
