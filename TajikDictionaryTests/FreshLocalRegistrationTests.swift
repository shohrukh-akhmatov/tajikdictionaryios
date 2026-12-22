import CryptoKit
import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

final class FreshLocalRegistrationTests: XCTestCase {
    private let emptyDomains = [
        FreshLocalRawDomain(name: "tj.tajikdictionary", keys: []),
        FreshLocalRawDomain(name: "group.com.shohlabs.langlearn", keys: []),
    ]

    @MainActor
    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("app-support", isDirectory: true)
        let group = root.appendingPathComponent("group-support", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(app, group)
    }

    /// Synthetic positively known path/domain proof only. Actual implicit
    /// default config/app-group/no-open startup provenance remains unverified.
    @MainActor
    private func proof(_ app: URL, _ group: URL,
                       reader: (@MainActor () -> [FreshLocalRawDomain]?)? = nil) -> FreshLocalNoOpenPristineProof {
        .init(appSupportRoot: app, verifiedLocalRoots: [app, group],
              exactImplicitLegacyStore: app.appendingPathComponent("fixture-implicit.store"),
              otherKnownLegacyStores: [], otherKnownLegacyDirectories: [],
              originalRawDomains: emptyDomains,
              readCurrentRawDomains: reader ?? { self.emptyDomains })
    }

    @MainActor
    private func prepared(_ proof: FreshLocalNoOpenPristineProof) throws -> FreshLocalRegistrationLease {
        guard case .prepared(let lease) = FreshLocalRegistration.prepare(
            proof: proof, intent: .explicitlyStartNewLocalLearner) else {
            throw NSError(domain: "FreshLocalRegistrationFixture", code: 1)
        }
        return lease
    }

    @MainActor
    private func pending(_ app: URL) throws -> (FreshLocalPendingRecord, Data) {
        let bytes = try Data(contentsOf: app.appendingPathComponent(FreshLocalRegistration.pendingName))
        return (try JSONDecoder().decode(FreshLocalPendingRecord.self, from: bytes), bytes)
    }

    @MainActor
    private func assertRefused(_ proof: FreshLocalNoOpenPristineProof,
                               file: StaticString = #filePath, line: UInt = #line) {
        guard case .refused = FreshLocalRegistration.prepare(proof: proof,
                    intent: .explicitlyStartNewLocalLearner) else {
            return XCTFail("non-pristine registration was not refused", file: file, line: line)
        }
    }

    @MainActor
    func testLegacyFilesSidecarsUnknownDomainsAndOrphanDenyBeforePending() throws {
        try fixture { app, group in
            assertRefused(proof(app, group, reader: { nil }))
            assertRefused(proof(app, group, reader: {
                [FreshLocalRawDomain(name: "tj.tajikdictionary", keys: ["profiles_json_v1"]),
                 FreshLocalRawDomain(name: "group.com.shohlabs.langlearn", keys: [])]
            }))
            let legacy = app.appendingPathComponent("fixture-implicit.store")
            let sidecar = URL(fileURLWithPath: legacy.path + "-wal")
            try Data([1]).write(to: sidecar)
            assertRefused(proof(app, group))
            try FileManager.default.removeItem(at: sidecar)
            try Data([7,8]).write(to: legacy)
            assertRefused(proof(app, group))
            XCTAssertEqual(try Data(contentsOf: legacy), Data([7,8]))
            try FileManager.default.removeItem(at: legacy)
            let backups = app.appendingPathComponent("TajikDictionary/Backups", isDirectory: true)
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            let oldBackup = backups.appendingPathComponent("tajik-dictionary-profiles.json")
            try Data([9]).write(to: oldBackup)
            assertRefused(proof(app, group))
            XCTAssertEqual(try Data(contentsOf: oldBackup), Data([9]))
            try FileManager.default.removeItem(at: oldBackup)
            let groupOld = group.appendingPathComponent("unknown-store")
            try Data([3]).write(to: groupOld)
            assertRefused(proof(app, group))
            try FileManager.default.removeItem(at: groupOld)
            let orphan = app.appendingPathComponent(FreshLocalRegistration.privateDirectoryPrefix + UUID().uuidString)
            try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: false)
            assertRefused(proof(app, group))
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(FreshLocalRegistration.pendingName).path))
        }
    }

    @MainActor
    func testPendingIsDurableBeforeAllocationAndInterruptedPrepareCannotRemint() throws {
        try fixture { app, group in
            let evidence = proof(app, group)
            _ = try prepared(evidence)
            let (record, bytes) = try pending(app)
            XCTAssertEqual(record.version, 1)
            XCTAssertEqual(record.profileID, LearnerProfile.defaultProfileId)
            XCTAssertGreaterThan(record.createdAtMs, 0)
            XCTAssertTrue(QualifiedFavoriteOperationCodec.canonicalUUID(record.incarnation))
            XCTAssertTrue(QualifiedFavoriteOperationCodec.canonicalUUID(record.operationID))
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(record.reservedDirectory).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(FreshLocalRegistration.committedName).path))
            // Simulated process interruption: discard the one live lease.
            assertRefused(evidence)
            XCTAssertEqual(try pending(app).1, bytes)
        }
    }

    @MainActor
    func testCollisionAfterPendingNeverOverwritesOrAllocatesAnotherPath() throws {
        try fixture { app, group in
            let evidence = proof(app, group)
            let lease = try prepared(evidence)
            let (record, bytes) = try pending(app)
            let reserved = app.appendingPathComponent(record.reservedDirectory, isDirectory: true)
            try FileManager.default.createDirectory(at: reserved, withIntermediateDirectories: false)
            let sentinel = reserved.appendingPathComponent("do-not-overwrite")
            try Data([99]).write(to: sentinel)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .unconfirmed)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([99]))
            XCTAssertEqual(try pending(app).1, bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(FreshLocalRegistration.committedName).path))
            assertRefused(evidence)
        }
    }

    @MainActor
    func testExplicitFileBackedCompletePublishesOnlyOwnerAndImmutableBinding() throws {
        try fixture { app, group in
            let evidence = proof(app, group)
            let lease = try prepared(evidence)
            let (record, bytes) = try pending(app)
            guard case .committed(let committed, let pendingSHA256, let committedSHA256, _) = FreshLocalRegistration.complete(lease) else {
                return XCTFail("actual exclusive journal and SwiftData registration must succeed without bypass")
            }
            XCTAssertEqual(committed.pending, record)
            XCTAssertEqual(committed.originalOwnerBinding.scope, record.scope)
            XCTAssertEqual(try pending(app).1, bytes)
            let commitURL = app.appendingPathComponent(FreshLocalRegistration.committedName)
            let commitment = try Data(contentsOf: commitURL)
            XCTAssertEqual(pendingSHA256, FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes)))
            XCTAssertEqual(committedSHA256, FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: commitment)))
            XCTAssertEqual(try JSONDecoder().decode(FreshLocalCommittedRecord.self, from: commitment), committed)
            let storeURL = URL(fileURLWithPath: committed.canonicalStorePath)
            XCTAssertEqual(QualifiedStorePathAdmission.inspectPath(storeURL, under: app),
                .existing(committed.originalOwnerBinding.path))

            // Native fixture reopens only this explicitly new temp store.
            let schema = QualifiedFavoriteStoreSchema.additive
            let config = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
            let reopened = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(reopened)
            let owners = try context.fetch(FetchDescriptor<QualifiedFavoriteLearnerRecord>())
            XCTAssertEqual(owners.count, 1)
            XCTAssertEqual(owners.first?.profileIDBytes, record.scope.profileIDBytes)
            XCTAssertEqual(owners.first?.profileCreatedAtMs, record.createdAtMs)
            XCTAssertEqual(owners.first?.incarnation, record.incarnation)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<FavoriteItem>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<FlashcardProgress>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()), 0)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
            assertRefused(evidence)
            XCTAssertEqual(try Data(contentsOf: commitURL), commitment)
        }
    }

    @MainActor
    func testAfterActualOwnerSavePrepublicationFailureLeavesPendingAndStoreNoNewIdentity() throws {
        try fixture { app, group in
            var futureStore: URL?
            var observedAllocatedStore = false
            let evidence = proof(app, group, reader: {
                if let futureStore, FileManager.default.fileExists(atPath: futureStore.path) {
                    if observedAllocatedStore { return nil }
                    observedAllocatedStore = true
                }
                return self.emptyDomains
            })
            let lease = try prepared(evidence)
            let (record, bytes) = try pending(app)
            let url = app.appendingPathComponent(record.reservedDirectory, isDirectory: true)
                .appendingPathComponent(record.storeFileName)
            futureStore = url
            // Simulate loss of known-empty raw-domain authority after actual
            // owner save, before binding publication. Not a synthetic save ACK.
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .unconfirmed)
            XCTAssertTrue(observedAllocatedStore)
            XCTAssertEqual(try pending(app).1, bytes)
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(FreshLocalRegistration.committedName).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            let schema = QualifiedFavoriteStoreSchema.additive
            let reopened = try ModelContainer(for: schema,
                configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
            let owners = try ModelContext(reopened).fetch(FetchDescriptor<QualifiedFavoriteLearnerRecord>())
            XCTAssertEqual(owners.count, 1)
            XCTAssertEqual(owners.first?.incarnation, record.incarnation)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
            assertRefused(proof(app, group))
            XCTAssertEqual(try pending(app).1, bytes)
        }
    }

    @MainActor
    func testLegacyFileOrSidecarAppearingAfterAllocationBlocksOwnerSaveWithRawDomainsUnchanged() throws {
        for suffix in ["", "-wal"] {
            try fixture { app, group in
                var futureStore: URL?
                var injected = false
                let old = app.appendingPathComponent("fixture-implicit.store" + suffix)
                let sentinel = Data([17, 23, 42])
                let evidence = proof(app, group, reader: {
                    if let futureStore, FileManager.default.fileExists(atPath: futureStore.path), !injected {
                        do { try sentinel.write(to: old); injected = true }
                        catch { return nil }
                    }
                    // Raw preferences unchanged; a legacy opener need not
                    // modify them. The final full metadata gate must catch it.
                    return self.emptyDomains
                })
                let lease = try prepared(evidence)
                let (record, bytes) = try pending(app)
                let url = app.appendingPathComponent(record.reservedDirectory, isDirectory: true)
                    .appendingPathComponent(record.storeFileName)
                futureStore = url
                XCTAssertEqual(FreshLocalRegistration.complete(lease), .unconfirmed)
                XCTAssertTrue(injected)
                XCTAssertEqual(try Data(contentsOf: old), sentinel)
                XCTAssertEqual(try pending(app).1, bytes)
                XCTAssertFalse(FileManager.default.fileExists(atPath: app.appendingPathComponent(FreshLocalRegistration.committedName).path))
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
                // The legacy footprint appeared before the owner save. A
                // freshly allocated orphan is retained but has no owner row.
                let schema = QualifiedFavoriteStoreSchema.additive
                let reopened = try ModelContainer(for: schema,
                    configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
                XCTAssertEqual(try ModelContext(reopened).fetchCount(FetchDescriptor<QualifiedFavoriteLearnerRecord>()), 0)
                XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
                assertRefused(proof(app, group))
                XCTAssertEqual(try Data(contentsOf: old), sentinel)
            }
        }
    }

    @MainActor
    func testLegacyFootprintAppearingAfterBindingWriteReturnsUnconfirmedNeverSuccess() throws {
        try fixture { app, group in
            let commitURL = app.appendingPathComponent(FreshLocalRegistration.committedName)
            let old = app.appendingPathComponent("fixture-implicit.store-shm")
            let sentinel = Data([6, 7, 8])
            var injected = false
            let evidence = proof(app, group, reader: {
                if FileManager.default.fileExists(atPath: commitURL.path), !injected {
                    do { try sentinel.write(to: old); injected = true }
                    catch { return nil }
                }
                return self.emptyDomains
            })
            let lease = try prepared(evidence)
            let (record, bytes) = try pending(app)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .unconfirmed)
            XCTAssertTrue(injected)
            XCTAssertEqual(try Data(contentsOf: old), sentinel)
            XCTAssertEqual(try pending(app).1, bytes)
            // The immutable binding bytes may have committed, but the source
            // must not advertise success or automatically adopt/remint them.
            let commitBytes = try Data(contentsOf: commitURL)
            let historical = try JSONDecoder().decode(FreshLocalCommittedRecord.self, from: commitBytes)
            XCTAssertEqual(historical.pending, record)
            XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
            assertRefused(proof(app, group))
            XCTAssertEqual(try Data(contentsOf: commitURL), commitBytes)
            XCTAssertEqual(try Data(contentsOf: old), sentinel)
        }
    }

    @MainActor
    func testReplacingNewMainFileAfterEvidenceCallbackNeverAcknowledgesStaleBinding() throws {
        for afterBinding in [false, true] {
            try fixture { app, group in
                let commitURL = app.appendingPathComponent(FreshLocalRegistration.committedName)
                let sentinel = Data([31, 41, 59])
                var futureStore: URL?
                var retainedOldStore: URL?
                var injected = false
                let evidence = proof(app, group, reader: {
                    if let futureStore, !injected,
                       FileManager.default.fileExists(atPath: futureStore.path),
                       !afterBinding || FileManager.default.fileExists(atPath: commitURL.path) {
                        do {
                            let orphan = futureStore.deletingLastPathComponent().appendingPathComponent("original-orphan.store")
                            try FileManager.default.moveItem(at: futureStore, to: orphan)
                            try sentinel.write(to: futureStore)
                            retainedOldStore = orphan
                            injected = true
                        } catch { return nil }
                    }
                    // Same directory and raw domains, no legacy footprint.
                    // The actual DB path stamp must be checked AFTER this callback.
                    return self.emptyDomains
                })
                let lease = try prepared(evidence)
                let (record, bytes) = try pending(app)
                let url = app.appendingPathComponent(record.reservedDirectory, isDirectory: true)
                    .appendingPathComponent(record.storeFileName)
                futureStore = url
                XCTAssertEqual(FreshLocalRegistration.complete(lease), .unconfirmed)
                XCTAssertTrue(injected)
                let orphan = try XCTUnwrap(retainedOldStore)
                XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
                XCTAssertEqual(try Data(contentsOf: url), sentinel)
                XCTAssertEqual(try pending(app).1, bytes)
                XCTAssertEqual(FreshLocalRegistration.complete(lease), .refused)
                assertRefused(proof(app, group))
                if afterBinding {
                    let committedBytes = try Data(contentsOf: commitURL)
                    let historical = try JSONDecoder().decode(FreshLocalCommittedRecord.self, from: committedBytes)
                    let replacement = QualifiedStorePathAdmission.inspectPath(url, under: app)
                    XCTAssertNotEqual(replacement, .existing(historical.originalOwnerBinding.path))
                    XCTAssertEqual(try Data(contentsOf: commitURL), committedBytes)
                } else {
                    XCTAssertFalse(FileManager.default.fileExists(atPath: commitURL.path))
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
                XCTAssertEqual(try Data(contentsOf: url), sentinel)
            }
        }
    }

    @MainActor
    func testExplicitSuccessPublicationIsSeparateAndOneUse() throws {
        try fixture { app, group in
            let evidence = proof(app, group)
            let lease = try prepared(evidence)
            let result = FreshLocalRegistration.complete(lease)
            guard case .committed(let committed, let pendingSHA256, let committedSHA256, _) = result
            else { return XCTFail("complete must succeed") }
            let url = app.appendingPathComponent(FreshLocalRegistration.publicationName)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            guard case .published(let published, let sha) = FreshLocalRegistration.publishSuccessful(result)
            else { return XCTFail("explicit publication must succeed") }
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(published.version, 1)
            XCTAssertEqual(published.committed, committed)
            XCTAssertEqual(published.pendingSHA256, pendingSHA256)
            XCTAssertEqual(published.committedSHA256, committedSHA256)
            XCTAssertEqual(try JSONDecoder().decode(FreshLocalPublicationRecord.self, from: bytes), published)
            XCTAssertEqual(sha, FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes)))
            XCTAssertEqual(FreshLocalRegistration.publishSuccessful(result), .refused)
            XCTAssertEqual(FreshLocalRegistration.publishSuccessful(.unconfirmed), .refused)
            XCTAssertEqual(FreshLocalRegistration.publishSuccessful(.refused), .refused)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            assertRefused(evidence)
        }
    }

    @MainActor
    func testPublicationConsumesSuccessOnPreexistingMarkerOrStaleRawProof() throws {
        for existingMarker in [false, true] {
            try fixture { app, group in
                var stale = false
                let evidence = proof(app, group, reader: { stale ? nil : self.emptyDomains })
                let result = FreshLocalRegistration.complete(try prepared(evidence))
                guard case .committed = result else { return XCTFail("complete must succeed") }
                let url = app.appendingPathComponent(FreshLocalRegistration.publicationName)
                let sentinel = Data([3, 1, 4])
                if existingMarker { try sentinel.write(to: url) } else { stale = true }
                XCTAssertEqual(FreshLocalRegistration.publishSuccessful(result), .refused)
                stale = false
                XCTAssertEqual(FreshLocalRegistration.publishSuccessful(result), .refused)
                if existingMarker { XCTAssertEqual(try Data(contentsOf: url), sentinel) }
                else { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
                assertRefused(evidence)
            }
        }
    }

    @MainActor
    func testPostPublicationUncertaintyNeverAcknowledgesOrRemints() throws {
        try fixture { app, group in
            let url = app.appendingPathComponent(FreshLocalRegistration.publicationName)
            let old = app.appendingPathComponent("fixture-implicit.store-wal")
            let sentinel = Data([2, 7, 1, 8])
            var injected = false
            let evidence = proof(app, group, reader: {
                if FileManager.default.fileExists(atPath: url.path), !injected {
                    do { try sentinel.write(to: old); injected = true } catch { return nil }
                }
                return self.emptyDomains
            })
            let result = FreshLocalRegistration.complete(try prepared(evidence))
            guard case .committed = result else { return XCTFail("complete must succeed") }
            XCTAssertEqual(FreshLocalRegistration.publishSuccessful(result), .unconfirmed)
            XCTAssertTrue(injected)
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(try Data(contentsOf: old), sentinel)
            XCTAssertEqual(FreshLocalRegistration.publishSuccessful(result), .refused)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            assertRefused(evidence)
        }
    }

}
