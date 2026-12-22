import Foundation
import XCTest
@testable import TajikDictionary

/// AUTHORED / UNRUN on Windows (no xcodebuild/swiftc). Run via Xcode on macOS.
/// Tests strictly read-only pre-open storage inventory and the fail-closed v3 restore gate.
final class PreOpenLegacyInventoryTests: XCTestCase {
    private func makeFixture(_ body: (URL, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreOpenInventory-\(UUID().uuidString)", isDirectory: true)
        let appSupport = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let backups = appSupport.appendingPathComponent("TajikDictionary/Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(appSupport, documents, backups)
    }

    func testPristineEmptyDirectoriesClassifyPristine() throws {
        try makeFixture { appSupport, documents, backups in
            let inventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(inventory.classification, .pristine)
            XCTAssertTrue(inventory.canAssumePristineInstall)
            XCTAssertFalse(inventory.hasAnyLegacyData)
            XCTAssertTrue(inventory.legacyStores.isEmpty)
            XCTAssertTrue(inventory.sidecars.isEmpty)
            XCTAssertTrue(inventory.orphanSidecars.isEmpty)
            XCTAssertTrue(inventory.opaqueLegacyBackupFiles.isEmpty)
            XCTAssertTrue(inventory.freshRegistrationMarkers.isEmpty)
            XCTAssertTrue(inventory.ambiguousEntries.isEmpty)
            XCTAssertTrue(inventory.unreadablePaths.isEmpty)
        }
    }

    func testLegacyDefaultAndProfileStoresWithSidecarsClassifyLegacyDetected() throws {
        try makeFixture { appSupport, documents, backups in
            let learning = appSupport.appendingPathComponent("TajikDictionary/learning", isDirectory: true)
            try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)

            let defaultStore = appSupport.appendingPathComponent("default.store")
            let defaultWal = URL(fileURLWithPath: defaultStore.path + "-wal")
            let defaultShm = URL(fileURLWithPath: defaultStore.path + "-shm")
            let profileStore = learning.appendingPathComponent("learning_p_abc123.store")
            let profileJournal = URL(fileURLWithPath: profileStore.path + "-journal")

            try Data([1, 2, 3]).write(to: defaultStore)
            try Data([4, 5]).write(to: defaultWal)
            try Data([6]).write(to: defaultShm)
            try Data([7, 8, 9]).write(to: profileStore)
            try Data([10]).write(to: profileJournal)

            let inventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(inventory.classification, .legacyDetected)
            XCTAssertFalse(inventory.canAssumePristineInstall)
            XCTAssertTrue(inventory.hasAnyLegacyData)
            XCTAssertTrue(inventory.orphanSidecars.isEmpty)
            XCTAssertEqual(inventory.legacyStores.count, 2)
            XCTAssertEqual(inventory.legacyStores.first { $0.kind == .defaultStore }?.presentSidecars, ["-shm", "-wal"])
            XCTAssertEqual(inventory.legacyStores.first { $0.kind == .profileScopedStore }?.presentSidecars, ["-journal"])
            // Read-only invariant: raw bytes untouched.
            XCTAssertEqual(try Data(contentsOf: defaultStore), Data([1, 2, 3]))
            XCTAssertEqual(try Data(contentsOf: profileStore), Data([7, 8, 9]))
        }
    }

    func testOrphanWalShmJournalAndSymlinkSidecarsClassifyAmbiguousSidecar() throws {
        try makeFixture { appSupport, documents, backups in
            let orphanWal = appSupport.appendingPathComponent("default.store-wal")
            try Data([1, 2]).write(to: orphanWal)
            let walInventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(walInventory.classification, .ambiguousSidecar)
            XCTAssertEqual(walInventory.orphanSidecars.count, 1)
            XCTAssertEqual(walInventory.orphanSidecars.first?.suffix, "-wal")
            XCTAssertFalse(walInventory.canAssumePristineInstall)

            try FileManager.default.removeItem(at: orphanWal)
            let orphanShm = appSupport.appendingPathComponent("legacy.sqlite-shm")
            try Data([3]).write(to: orphanShm)
            let shmInventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(shmInventory.classification, .ambiguousSidecar)
            XCTAssertEqual(shmInventory.orphanSidecars.first?.suffix, "-shm")

            try FileManager.default.removeItem(at: orphanShm)
            let tajikDir = appSupport.appendingPathComponent("TajikDictionary", isDirectory: true)
            try FileManager.default.createDirectory(at: tajikDir, withIntermediateDirectories: true)
            let symlinkDir = tajikDir.appendingPathComponent("learning", isDirectory: false)
            try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: documents)
            let linkInventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(linkInventory.classification, .ambiguousSidecar)
            XCTAssertFalse(linkInventory.ambiguousEntries.isEmpty)
        }
    }

    func testHiddenDefaultAndGuestStoresAndFreshMarkersAreDetected() throws {
        try makeFixture { appSupport, documents, backups in
            let hidden = appSupport.appendingPathComponent(".default.store")
            let guest = appSupport.appendingPathComponent("guest_learner.store")
            let marker = appSupport.appendingPathComponent(FreshLocalRegistration.pendingName)
            let freshDir = appSupport.appendingPathComponent(
                FreshLocalRegistration.privateDirectoryPrefix + "test-op",
                isDirectory: true
            )
            try Data([1]).write(to: hidden)
            try Data([2]).write(to: guest)
            try Data("{}".utf8).write(to: marker)
            try FileManager.default.createDirectory(at: freshDir, withIntermediateDirectories: true)

            let inventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(inventory.classification, .legacyDetected)
            XCTAssertTrue(inventory.legacyStores.contains { $0.kind == .hiddenDefaultStore })
            XCTAssertTrue(inventory.legacyStores.contains { $0.kind == .guestStore })
            XCTAssertEqual(inventory.freshRegistrationMarkers.count, 2)
        }
    }

    func testOpaqueV1V2AndProfilesBackupFilesArePreservedRawAndDetected() throws {
        try makeFixture { appSupport, documents, backups in
            let row = FavoritesBackup.Record(entryId: 42, lang: "tg", headword: "китоб", preview: "book", addedAt: 100)
            let v1Bytes = try FavoritesBackup.encodeRecords([row], exportedAtMs: 100)
            let favoriteItem = FavoriteItem(entryId: 42, lang: "tg", headword: "китоб", preview: "book", addedAt: Date(timeIntervalSince1970: 0.1))
            let v2Bytes = try FavoritesBackup.encodeFull(
                favorites: [favoriteItem],
                flashcards: [],
                dailyLogs: [],
                placement: nil,
                exportedAt: Date(timeIntervalSince1970: 1)
            )
            let profileEntry = FavoritesBackup.ProfileEntryBackup(
                profile: LearnerProfile.defaultProfile(),
                settings: .init(),
                favorites: [row],
                flashcards: [],
                dailyLogs: [],
                deletedFavoriteIds: [42]
            )
            let profilesBytes = try FavoritesBackup.encodeProfiles(
                profiles: [profileEntry],
                activeProfileId: profileEntry.profile.id,
                exportedAt: Date(timeIntervalSince1970: 1)
            )
            let v1URL = backups.appendingPathComponent("backup-v1.json")
            let v2URL = backups.appendingPathComponent("backup-v2.json")
            let profilesURL = documents.appendingPathComponent("tajik-dictionary-profiles.json")
            try v1Bytes.write(to: v1URL)
            try v2Bytes.write(to: v2URL)
            try profilesBytes.write(to: profilesURL)

            let inventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(inventory.classification, .legacyDetected)
            XCTAssertEqual(inventory.opaqueLegacyBackupFiles.count, 3)
            XCTAssertTrue(inventory.opaqueLegacyBackupFiles.contains { $0.kind == .legacySingleV1V2(version: .v1) })
            XCTAssertTrue(inventory.opaqueLegacyBackupFiles.contains { $0.kind == .legacySingleV1V2(version: .v2) })
            XCTAssertTrue(inventory.opaqueLegacyBackupFiles.contains { $0.kind == .legacyProfilesV1(version: .v1) })
            // Raw files preserved byte-for-byte; no rewrite, no delete, no ID remap.
            XCTAssertEqual(try Data(contentsOf: v1URL), v1Bytes)
            XCTAssertEqual(try Data(contentsOf: v2URL), v2Bytes)
            XCTAssertEqual(try Data(contentsOf: profilesURL), profilesBytes)
        }
    }

    func testUnreadableAndNilRootsFailClosedWithoutDestructiveFallback() throws {
        let nilRootInventory = PreOpenLegacyInventory.scan(
            appSupportDirectory: nil,
            documentsDirectory: nil,
            backupDirectories: []
        )
        XCTAssertEqual(nilRootInventory.classification, .unreadable)
        XCTAssertFalse(nilRootInventory.canAssumePristineInstall)
        XCTAssertFalse(nilRootInventory.unreadablePaths.isEmpty)

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotADir-\(UUID().uuidString)")
        try Data([1, 2, 3]).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let fileAsRootInventory = PreOpenLegacyInventory.scan(
            appSupportDirectory: tempFile,
            documentsDirectory: nil,
            backupDirectories: []
        )
        XCTAssertEqual(fileAsRootInventory.classification, .unreadable)
        XCTAssertFalse(fileAsRootInventory.canAssumePristineInstall)
        // Must not delete or alter the file.
        XCTAssertEqual(try Data(contentsOf: tempFile), Data([1, 2, 3]))
    }

    func testV3RestoreGateStrictlyFailsClosed() throws {
        try makeFixture { appSupport, documents, backups in
            let pristine = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertTrue(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: pristine,
                backupProofVerified: true,
                sameOwnerMatched: true,
                freshReadbackVerified: true
            ))
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: pristine,
                backupProofVerified: false,
                sameOwnerMatched: true,
                freshReadbackVerified: true
            ))
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: pristine,
                backupProofVerified: true,
                sameOwnerMatched: false,
                freshReadbackVerified: true
            ))
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: pristine,
                backupProofVerified: true,
                sameOwnerMatched: true,
                freshReadbackVerified: false
            ))

            // Opaque v1/v2 backup file must block auto-merge even when all proofs are true.
            let row = FavoritesBackup.Record(entryId: 7, lang: "tg", headword: "об", preview: "water", addedAt: 1)
            try FavoritesBackup.encodeRecords([row], exportedAtMs: 1)
                .write(to: backups.appendingPathComponent("legacy-v1.json"))
            let legacyInv = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(legacyInv.classification, .legacyDetected)
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: legacyInv,
                backupProofVerified: true,
                sameOwnerMatched: true,
                freshReadbackVerified: true
            ))

            // Ambiguous sidecar and unreadable inventories must fail closed.
            let orphanWal = appSupport.appendingPathComponent("default.store-wal")
            try Data([1]).write(to: orphanWal)
            let ambiguousInv = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            XCTAssertEqual(ambiguousInv.classification, .ambiguousSidecar)
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: ambiguousInv,
                backupProofVerified: true,
                sameOwnerMatched: true,
                freshReadbackVerified: true
            ))

            let unreadableInv = PreOpenLegacyInventory.scan(
                appSupportDirectory: nil,
                documentsDirectory: nil,
                backupDirectories: []
            )
            XCTAssertEqual(unreadableInv.classification, .unreadable)
            XCTAssertFalse(PreOpenLegacyInventory.canAuthorizeV3QualifiedRestore(
                inventory: unreadableInv,
                backupProofVerified: true,
                sameOwnerMatched: true,
                freshReadbackVerified: true
            ))
        }
    }

    @MainActor
    func testSettingsStoreCapturesPreOpenInventoryWithoutOpeningContainer() throws {
        try makeFixture { appSupport, documents, backups in
            let suite = "preopen-settings-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let inventory = PreOpenLegacyInventory.scan(
                appSupportDirectory: appSupport,
                documentsDirectory: documents,
                backupDirectories: [backups]
            )
            let settings = SettingsStore(defaults: defaults, preOpenInventory: inventory)
            XCTAssertEqual(settings.preOpenInventory, inventory)
            XCTAssertNil(settings.registeredModelContainerID(for: settings.activeProfileId))
        }
    }
}
