import CryptoKit
import Darwin
import Foundation
import SwiftData

/// Future startup must establish the actual no-open implicit SwiftData URL,
/// all local/app-group roots and pre-init raw defaults domains. No producer for
/// this proof is wired: absence after SettingsStore initialization is not
/// evidence of a pristine install, nor is local absence historical provenance.
struct FreshLocalRawDomain: Equatable {
    let name: String
    let keys: [String]
}

struct FreshLocalNoOpenPristineProof {
    let appSupportRoot: URL
    let verifiedLocalRoots: [URL]
    let exactImplicitLegacyStore: URL
    let otherKnownLegacyStores: [URL]
    let otherKnownLegacyDirectories: [URL]
    let originalRawDomains: [FreshLocalRawDomain]
    /// Return nil if any original domain's actual raw state is unknown.
    let readCurrentRawDomains: @MainActor () -> [FreshLocalRawDomain]?
}

/// Only an explicit future no-account "new local learner" confirmation may
/// supply this intent. Never invoked automatically by existing startup.
enum FreshLocalRegistrationIntent {
    case explicitlyStartNewLocalLearner
}

struct FreshLocalPendingRecord: Codable, Equatable {
    let version: Int
    let operationID: String
    let profileID: String
    let role: String
    let createdAtMs: Int64
    let incarnation: String
    let reservedDirectory: String
    let storeFileName: String

    var scope: QualifiedFavoriteStoreScope {
        .init(profileIDBytes: Data(profileID.utf8), profileCreatedAtMs: createdAtMs, incarnation: incarnation)
    }
}

/// Immutable binding publication only. Settings registry/activation publication
/// and an explicit verified continuation after interruption are later gates.
struct FreshLocalCommittedRecord: Codable, Equatable {
    let version: Int
    let pending: FreshLocalPendingRecord
    let canonicalStorePath: String
    let fileDevice: Int64
    let fileInode: UInt64
    let fileBirthSeconds: Int64
    let fileBirthNanoseconds: Int64

    var originalOwnerBinding: QualifiedStoreOriginalOwnerBinding {
        .init(scope: pending.scope, path: .init(canonicalPath: canonicalStorePath,
            file: .init(device: fileDevice, inode: fileInode, birthSeconds: fileBirthSeconds,
                        birthNanoseconds: fileBirthNanoseconds)))
    }
}

@MainActor
final class FreshLocalRegistrationLease {
    fileprivate let proof: FreshLocalNoOpenPristineProof
    fileprivate let pending: FreshLocalPendingRecord
    fileprivate let exactPending: Data
    fileprivate let supportRoot: String
    fileprivate let supportDevice: Int64
    fileprivate let supportInode: UInt64
    private var unused = true

    fileprivate init(proof: FreshLocalNoOpenPristineProof, pending: FreshLocalPendingRecord,
                     exactPending: Data, supportRoot: String, supportDevice: Int64, supportInode: UInt64) {
        self.proof = proof
        self.pending = pending
        self.exactPending = exactPending
        self.supportRoot = supportRoot
        self.supportDevice = supportDevice
        self.supportInode = supportInode
    }

    fileprivate func consume() -> Bool {
        guard unused else { return false }
        unused = false
        return true
    }
}

enum FreshLocalPrepareResult {
    case prepared(FreshLocalRegistrationLease)
    case refused
    case unconfirmed
}

/// In-memory authority from the sole successful complete() return. It cannot
/// be reconstructed from a surviving marker. Copies of the result share one
/// object and therefore one publication attempt.
final class FreshLocalSuccessfulCommit: Equatable {
    fileprivate let lease: FreshLocalRegistrationLease
    fileprivate let record: FreshLocalCommittedRecord
    fileprivate let committedBytes: Data
    fileprivate let directoryInfo: stat
    fileprivate let container: ModelContainer
    fileprivate let pendingSHA256: String
    fileprivate let committedSHA256: String
    private var unused = true

    @MainActor
    fileprivate init(lease: FreshLocalRegistrationLease, record: FreshLocalCommittedRecord,
                     committedBytes: Data, directoryInfo: stat, container: ModelContainer,
                     pendingSHA256: String, committedSHA256: String) {
        self.lease = lease
        self.record = record
        self.committedBytes = committedBytes
        self.directoryInfo = directoryInfo
        self.container = container
        self.pendingSHA256 = pendingSHA256
        self.committedSHA256 = committedSHA256
    }

    static func == (lhs: FreshLocalSuccessfulCommit, rhs: FreshLocalSuccessfulCommit) -> Bool {
        lhs === rhs
    }

    @MainActor
    fileprivate func consume() -> Bool {
        guard unused else { return false }
        unused = false
        return true
    }
}

struct FreshLocalPublicationRecord: Codable, Equatable {
    let version: Int
    let committed: FreshLocalCommittedRecord
    let pendingSHA256: String
    let committedSHA256: String
}

enum FreshLocalPublicationResult: Equatable {
    case published(FreshLocalPublicationRecord, publicationSHA256: String)
    case refused
    case unconfirmed
}

enum FreshLocalCommitResult: Equatable {
    case committed(FreshLocalCommittedRecord, pendingSHA256: String, committedSHA256: String, success: FreshLocalSuccessfulCommit)
    case refused
    case unconfirmed
}

/// Private conditional real producer. This is not a SettingsStore initializer,
/// a migration/recovery action or a public UI. No automatic adoption of a
/// pending/orphan/committed file, no cleanup, overwrite, or destructive retry.
@MainActor
enum FreshLocalRegistration {
    nonisolated static let pendingName = "JahonFreshRegistration-v1.pending"
    nonisolated static let committedName = "JahonFreshRegistration-v1.committed"
    nonisolated static let publicationName = "JahonFreshRegistration-v1.published"
    nonisolated static let privateDirectoryPrefix = "JahonFreshLocal-v1-"
    private static let maxRecordBytes = 65_536

    private struct Root {
        let path: String
        let device: Int64
        let inode: UInt64
    }

    private enum StatResult {
        case found(stat), absent, unknown
    }

    private static func statPath(_ path: String) -> StatResult {
        var info = stat()
        let result = path.withCString { Darwin.lstat($0, &info) }
        if result == 0 { return .found(info) }
        return errno == ENOENT ? .absent : .unknown
    }

    private static func isDirectory(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    private static func isRegularSingleLink(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && info.st_nlink == 1 && info.st_ino > 0
    }

    private static func root(_ url: URL) -> Root? {
        guard url.isFileURL, url.query == nil, url.fragment == nil else { return nil }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard !path.isEmpty, path != "/", case .found(let info) = statPath(path),
              isDirectory(info), info.st_ino > 0 else { return nil }
        return .init(path: path, device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    private static func rootMatches(_ root: Root, fd: Int32) -> Bool {
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, isDirectory(info),
              Int64(info.st_dev) == root.device, UInt64(info.st_ino) == root.inode,
              case .found(let named) = statPath(root.path), isDirectory(named),
              Int64(named.st_dev) == root.device, UInt64(named.st_ino) == root.inode else { return false }
        return true
    }

    private static func openRoot(_ root: Root) -> Int32? {
        let fd = root.path.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        guard rootMatches(root, fd: fd) else { _ = Darwin.close(fd); return nil }
        return fd
    }

    private static func nameState(_ fd: Int32, _ name: String) -> StatResult {
        var info = stat()
        let rc = name.withCString { Darwin.fstatat(fd, $0, &info, AT_SYMLINK_NOFOLLOW) }
        if rc == 0 { return .found(info) }
        return errno == ENOENT ? .absent : .unknown
    }

    /// Verify exact raw domains captured before existing Settings init and
    /// re-observed immediately before each side effect. Unknown is not empty.
    private static func domainsEmpty(_ proof: FreshLocalNoOpenPristineProof) -> Bool {
        let originals = proof.originalRawDomains.sorted { $0.name < $1.name }
        guard originals.count == 2, Set(originals.map(\.name)) == ["tj.tajikdictionary", "group.com.shohlabs.langlearn"],
              originals.allSatisfy({ $0.keys.isEmpty }),
              let current = proof.readCurrentRawDomains()?.sorted(by: { $0.name < $1.name })
        else { return false }
        return current == originals
    }

    /// A trusted future startup proof provides exact legacy file URLs, not a
    /// guessed default.store. All known legacy files + sidecars must be absent.
    /// The existing path checker permits known distinct absence only; unknown
    /// parents, inaccessible paths, sidecars or aliases fail closed.
    private static func legacyStoreAbsent(_ url: URL, roots: [URL]) -> Bool {
        var sawAbsence = false
        for rootURL in roots {
            if case .absentWithoutProvenance = QualifiedStorePathAdmission.inspectPath(url, under: rootURL) {
                sawAbsence = true
            }
        }
        return sawAbsence
    }

    /// Check a known directory by its trusted parent components; no link
    /// traversal or unknown metadata. Missing exact component is absence;
    /// otherwise require an empty ordinary directory, never remove anything.
    private static func knownDirectoryEmptyOrAbsent(_ url: URL, under root: Root) -> Bool {
        guard url.isFileURL, url.path == url.standardizedFileURL.path else { return false }
        let prefix = Array((root.path + "/").utf8)
        let bytes = Array(url.path.utf8)
        guard bytes.starts(with: prefix),
              let tail = String(bytes: bytes.dropFirst(prefix.count), encoding: .utf8) else { return false }
        let components = tail.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var parent = root.path
        for part in components {
            guard !part.isEmpty, part != ".", part != "..",
                  part.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                    (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return false }
            let folded = part.lowercased()
            let matching = names.filter { $0.lowercased() == folded }
            let path = parent + "/" + part
            if matching.isEmpty {
                if case .absent = statPath(path) { return true }
                return false
            }
            guard matching.count == 1, matching[0].utf8.elementsEqual(part.utf8),
                  case .found(let info) = statPath(path), isDirectory(info) else { return false }
            parent = path
        }
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return false }
        return contents.isEmpty
    }

    /// Recheck the complete legacy absence and exact allowed own footprints
    /// before allocation, owner save, binding publication and after publication.
    /// The raw-domain observer runs FIRST; no callback follows the metadata
    /// verification before a write. Native concurrent descriptor races remain held.
    private static func pristine(_ proof: FreshLocalNoOpenPristineProof, root: Root,
                                 fd: Int32, expectedPending: Data?,
                                 allowedAllocation: (name: String, info: stat)? = nil,
                                 expectedCommit: Data? = nil,
                                 expectedPublication: Data? = nil) -> Bool {
        guard domainsEmpty(proof) else { return false }
        let knownRoots = proof.verifiedLocalRoots.compactMap { Self.root($0) }
        guard rootMatches(root, fd: fd),
              knownRoots.count == proof.verifiedLocalRoots.count, knownRoots.count >= 2,
              Set(knownRoots.map(\.path)).count == knownRoots.count,
              knownRoots.contains(where: { $0.path == root.path }),
              knownRoots.filter({ $0.path != root.path }).allSatisfy({
                  guard let names = try? FileManager.default.contentsOfDirectory(atPath: $0.path) else { return false }
                  return names.isEmpty
              }),
              legacyStoreAbsent(proof.exactImplicitLegacyStore, roots: proof.verifiedLocalRoots),
              proof.otherKnownLegacyStores.allSatisfy({ legacyStoreAbsent($0, roots: proof.verifiedLocalRoots) })
        else { return false }

        let learning = URL(fileURLWithPath: root.path + "/TajikDictionary/learning", isDirectory: true)
        let backups = URL(fileURLWithPath: root.path + "/TajikDictionary/Backups", isDirectory: true)
        guard knownDirectoryEmptyOrAbsent(learning, under: root),
              knownDirectoryEmptyOrAbsent(backups, under: root),
              proof.otherKnownLegacyDirectories.allSatisfy({ directory in
                  proof.verifiedLocalRoots.contains { candidate in
                      guard let candidateRoot = Self.root(candidate) else { return false }
                      return knownDirectoryEmptyOrAbsent(directory, under: candidateRoot)
                  }
              }),
              let names = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              names.allSatisfy({ name in
                  name == "TajikDictionary" || (expectedPending != nil && name == pendingName) ||
                  (allowedAllocation.map { name == $0.name } ?? false) ||
                  (expectedCommit != nil && name == committedName) ||
                  (expectedPublication != nil && name == publicationName)
              })
        else { return false }

        // The one live allocation is the only permitted fresh directory.
        // Reject any case alias, replacement, or additional orphan footprint.
        let allocations = names.filter { $0.lowercased().hasPrefix(privateDirectoryPrefix.lowercased()) }
        if let allowedAllocation {
            guard allocations.count == 1, allocations[0].utf8.elementsEqual(allowedAllocation.name.utf8),
                  case .found(let current) = nameState(fd, allowedAllocation.name), isDirectory(current),
                  current.st_dev == allowedAllocation.info.st_dev, current.st_ino == allowedAllocation.info.st_ino,
                  current.st_birthtimespec.tv_sec == allowedAllocation.info.st_birthtimespec.tv_sec,
                  current.st_birthtimespec.tv_nsec == allowedAllocation.info.st_birthtimespec.tv_nsec,
                  current.st_uid == geteuid(), current.st_mode & mode_t(0o077) == 0
            else { return false }
        } else if !allocations.isEmpty {
            return false
        }
        let commitNames = names.filter { $0.lowercased() == committedName.lowercased() }
        if let expectedCommit {
            guard commitNames.count == 1, commitNames[0].utf8.elementsEqual(committedName.utf8),
                  readExact(fd: fd, name: committedName, bytes: expectedCommit) else { return false }
        } else {
            guard commitNames.isEmpty, case .absent = nameState(fd, committedName) else { return false }
        }

        let publicationNames = names.filter { $0.lowercased() == publicationName.lowercased() }
        if let expectedPublication {
            guard expectedCommit != nil, publicationNames.count == 1,
                  publicationNames[0].utf8.elementsEqual(publicationName.utf8),
                  readExact(fd: fd, name: publicationName, bytes: expectedPublication) else { return false }
        } else {
            guard publicationNames.isEmpty, case .absent = nameState(fd, publicationName) else { return false }
        }

        // No unknown legacy or orphan footprint in the known data subtree.
        if names.contains("TajikDictionary") {
            let dataPath = root.path + "/TajikDictionary"
            guard case .found(let info) = statPath(dataPath), isDirectory(info),
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: dataPath),
                  entries.allSatisfy({ $0 == "learning" || $0 == "Backups" })
            else { return false }
        }
        let pendingNames = names.filter { $0.lowercased() == pendingName.lowercased() }
        if let expectedPending {
            guard pendingNames.count == 1, pendingNames[0].utf8.elementsEqual(pendingName.utf8),
                  readExact(fd: fd, name: pendingName, bytes: expectedPending) else { return false }
        } else {
            guard pendingNames.isEmpty, case .absent = nameState(fd, pendingName) else { return false }
        }
        return rootMatches(root, fd: fd)
    }

    private static func encoded<T: Encodable>(_ value: T) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(value), !bytes.isEmpty, bytes.count <= maxRecordBytes
        else { return nil }
        return bytes
    }

    /// Exact bounded POSIX readback by directory descriptor, never following a
    /// symbolic link or accepting a multiply linked or replaced journal file.
    private static func readExact(fd: Int32, name: String, bytes: Data) -> Bool {
        let file = name.withCString { Darwin.openat(fd, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        guard file >= 0 else { return false }
        defer { _ = Darwin.close(file) }
        var before = stat()
        guard Darwin.fstat(file, &before) == 0, isRegularSingleLink(before),
              before.st_uid == geteuid(), before.st_mode & mode_t(0o077) == 0,
              before.st_size == off_t(bytes.count), !bytes.isEmpty, bytes.count <= maxRecordBytes
        else { return false }
        var buffer = [UInt8](repeating: 0, count: bytes.count)
        var offset = 0
        while offset < buffer.count {
            let count = buffer.count - offset
            let n = buffer.withUnsafeMutableBytes {
                Darwin.read(file, $0.baseAddress!.advanced(by: offset), count)
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return false }
            offset += n
        }
        var after = stat()
        guard Darwin.fstat(file, &after) == 0, isRegularSingleLink(after),
              after.st_uid == geteuid(), after.st_mode & mode_t(0o077) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
              case .found(let named) = nameState(fd, name), isRegularSingleLink(named),
              named.st_dev == before.st_dev, named.st_ino == before.st_ino, named.st_size == before.st_size
        else { return false }
        return Data(buffer) == bytes
    }

    /// Immutable journal publication: O_EXCL, write all bytes, sync file,
    /// close, sync containing directory, exact readback. Any failure after
    /// opening is uncertain; never unlink or overwrite the journal.
    private static func writeExclusive(fd: Int32, name: String, bytes: Data) -> Bool {
        guard !bytes.isEmpty, bytes.count <= maxRecordBytes else { return false }
        let file = name.withCString { Darwin.openat(fd, $0,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600)) }
        guard file >= 0 else { return false }
        var offset = 0
        var complete = true
        while offset < bytes.count {
            let count = bytes.count - offset
            let n = bytes.withUnsafeBytes { Darwin.write(file, $0.baseAddress!.advanced(by: offset), count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { complete = false; break }
            offset += n
        }
        let synced = complete && Darwin.fsync(file) == 0
        let closed = Darwin.close(file) == 0
        return synced && closed && Darwin.fsync(fd) == 0 && readExact(fd: fd, name: name, bytes: bytes)
    }

    /// Stage one: a positive local-only pristine proof and intentional fresh
    /// learner action; persist exact pending identity before any allocation.
    /// No automatic attempt on normal app startup.
    static func prepare(proof: FreshLocalNoOpenPristineProof,
                        intent: FreshLocalRegistrationIntent) -> FreshLocalPrepareResult {
        switch intent { case .explicitlyStartNewLocalLearner: break }
        guard let support = root(proof.appSupportRoot), let fd = openRoot(support) else { return .refused }
        defer { _ = Darwin.close(fd) }
        guard pristine(proof, root: support, fd: fd, expectedPending: nil) else { return .refused }
        let now = Date().timeIntervalSince1970 * 1000
        guard now.isFinite, now > 0, now < Double(QualifiedFavoriteOperationCodec.maxInteger) else { return .refused }
        let operation = UUID().uuidString.lowercased()
        let incarnation = UUID().uuidString.lowercased()
        let pending = FreshLocalPendingRecord(version: 1, operationID: operation,
            profileID: LearnerProfile.defaultProfileId, role: ProfileKind.adult.rawValue,
            createdAtMs: Int64(now), incarnation: incarnation,
            reservedDirectory: privateDirectoryPrefix + operation, storeFileName: "learning.store")
        guard let bytes = encoded(pending),
              case .absent = nameState(fd, pending.reservedDirectory) else { return .refused }
        // From here, failure may have left a pending marker. Never retry
        // automatically with a new UUID or erase a possibly durable intent.
        guard writeExclusive(fd: fd, name: pendingName, bytes: bytes),
              pristine(proof, root: support, fd: fd, expectedPending: bytes)
        else { return .unconfirmed }
        return .prepared(.init(proof: proof, pending: pending, exactPending: bytes,
            supportRoot: support.path, supportDevice: support.device, supportInode: support.inode))
    }

    private static func originallyEmpty(_ context: ModelContext, includingOwner: Bool) throws -> Bool {
        let counts = try [
            context.fetchCount(FetchDescriptor<FavoriteItem>()),
            context.fetchCount(FetchDescriptor<HistoryItem>()),
            context.fetchCount(FetchDescriptor<FlashcardProgress>()),
            context.fetchCount(FetchDescriptor<DailyStudyLog>()),
            context.fetchCount(FetchDescriptor<WeeklyChallengeRecord>()),
            context.fetchCount(FetchDescriptor<LeaderboardPeerEntry>()),
            context.fetchCount(FetchDescriptor<CoinTransactionRecord>()),
            context.fetchCount(FetchDescriptor<WeeklyHabitRecord>()),
            context.fetchCount(FetchDescriptor<GrammarTopicProgressRecord>()),
            context.fetchCount(FetchDescriptor<GrammarTestAttemptRecord>()),
            context.fetchCount(FetchDescriptor<ErrorEventRecord>()),
            context.fetchCount(FetchDescriptor<ReaderDocumentRecord>()),
            context.fetchCount(FetchDescriptor<MediaLessonProgressRecord>()),
            context.fetchCount(FetchDescriptor<ChunkCardRecord>()),
            context.fetchCount(FetchDescriptor<GradedStoryProgressRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteJournalRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteMaterializedRecord>()),
            context.fetchCount(FetchDescriptor<QualifiedFavoriteLegacyInboxRecord>()),
        ]
        guard counts.allSatisfy({ $0 == 0 }) else { return false }
        if includingOwner { return try context.fetchCount(FetchDescriptor<QualifiedFavoriteLearnerRecord>()) == 0 }
        return true
    }

    /// Check the actual new database name in the held private directory and
    /// the complete canonical path metadata after an evidence callback.
    /// No model open or content read here; actual SwiftData descriptor
    /// continuity remains a native/activation gate.
    private static func allocatedStoreMatches(_ expected: QualifiedStorePathStamp,
                                              url: URL, support: Root, privateFD: Int32,
                                              name: String) -> Bool {
        guard case .existing(let actual) = QualifiedStorePathAdmission.inspectPath(
                url, under: URL(fileURLWithPath: support.path, isDirectory: true)),
              actual == expected,
              case .found(let relativeFile) = nameState(privateFD, name),
              isRegularSingleLink(relativeFile), Int64(relativeFile.st_dev) == expected.file.device,
              UInt64(relativeFile.st_ino) == expected.file.inode,
              Int64(relativeFile.st_birthtimespec.tv_sec) == expected.file.birthSeconds,
              Int64(relativeFile.st_birthtimespec.tv_nsec) == expected.file.birthNanoseconds
        else { return false }
        return true
    }

    /// Stage two: exactly the one live pending lease. Reserve private directory
    /// exclusively, create explicit additive local-only store, commit one owner
    /// record with throwing save and fresh readback, then publish immutable
    /// binding bytes. Never publishes UserDefaults or activates startup.
    static func complete(_ lease: FreshLocalRegistrationLease) -> FreshLocalCommitResult {
        guard lease.consume() else { return .refused }
        let proof = lease.proof
        let pending = lease.pending
        guard let support = root(proof.appSupportRoot), support.path == lease.supportRoot,
              support.device == lease.supportDevice, support.inode == lease.supportInode,
              let fd = openRoot(support) else { return .unconfirmed }
        defer { _ = Darwin.close(fd) }
        guard pristine(proof, root: support, fd: fd, expectedPending: lease.exactPending),
              case .absent = nameState(fd, pending.reservedDirectory) else { return .unconfirmed }

        let made = pending.reservedDirectory.withCString { Darwin.mkdirat(fd, $0, mode_t(0o700)) }
        guard made == 0, Darwin.fsync(fd) == 0,
              case .found(let directoryInfo) = nameState(fd, pending.reservedDirectory), isDirectory(directoryInfo),
              directoryInfo.st_uid == geteuid(), directoryInfo.st_mode & mode_t(0o077) == 0,
              pristine(proof, root: support, fd: fd, expectedPending: lease.exactPending,
                       allowedAllocation: (pending.reservedDirectory, directoryInfo))
        else { return .unconfirmed }

        let privateFD = pending.reservedDirectory.withCString {
            Darwin.openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard privateFD >= 0 else { return .unconfirmed }
        defer { _ = Darwin.close(privateFD) }
        var openedDirectory = stat()
        guard Darwin.fstat(privateFD, &openedDirectory) == 0, isDirectory(openedDirectory),
              openedDirectory.st_dev == directoryInfo.st_dev, openedDirectory.st_ino == directoryInfo.st_ino
        else { return .unconfirmed }
        let privatePath = support.path + "/" + pending.reservedDirectory
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: privatePath), children.isEmpty
        else { return .unconfirmed }
        let storeURL = URL(fileURLWithPath: privatePath + "/" + pending.storeFileName)
        guard case .absentWithoutProvenance = QualifiedStorePathAdmission.inspectPath(
            storeURL, under: URL(fileURLWithPath: support.path, isDirectory: true)),
              readExact(fd: fd, name: pendingName, bytes: lease.exactPending)
        else { return .unconfirmed }

        do {
            let schema = QualifiedFavoriteStoreSchema.additive
            let configuration = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            guard container.configurations.count == 1, let actual = container.configurations.first,
                  !actual.isStoredInMemoryOnly, actual.url.standardizedFileURL.path == storeURL.standardizedFileURL.path,
                  let actualDirectory: stat = { () -> stat? in
                      guard case .found(let info) = nameState(fd, pending.reservedDirectory),
                            isDirectory(info) else { return nil }
                      return info
                  }(), actualDirectory.st_dev == directoryInfo.st_dev, actualDirectory.st_ino == directoryInfo.st_ino,
                  case .existing(let initialPath) = QualifiedStorePathAdmission.inspectPath(
                      storeURL, under: URL(fileURLWithPath: support.path, isDirectory: true))
            else { return .unconfirmed }
            let context = ModelContext(container)
            context.autosaveEnabled = false
            guard try originallyEmpty(context, includingOwner: true),
                  pristine(proof, root: support, fd: fd, expectedPending: lease.exactPending,
                           allowedAllocation: (pending.reservedDirectory, directoryInfo)),
                  allocatedStoreMatches(initialPath, url: storeURL, support: support,
                                        privateFD: privateFD, name: pending.storeFileName)
            else { return .unconfirmed }
            context.insert(QualifiedFavoriteLearnerRecord(profileIDBytes: pending.scope.profileIDBytes,
                profileCreatedAtMs: pending.createdAtMs, incarnation: pending.incarnation))
            do { try context.save() } catch {
                context.rollback()
                return .unconfirmed
            }
            let readback = ModelContext(container)
            readback.autosaveEnabled = false
            let owners = try readback.fetch(FetchDescriptor<QualifiedFavoriteLearnerRecord>())
            guard owners.count == 1, let owner = owners.first, owner.slot == 1,
                  owner.profileIDBytes == pending.scope.profileIDBytes,
                  owner.profileCreatedAtMs == pending.createdAtMs, owner.incarnation == pending.incarnation,
                  try originallyEmpty(readback, includingOwner: false),
                  rootMatches(support, fd: fd), readExact(fd: fd, name: pendingName, bytes: lease.exactPending),
                  case .found(let finalDirectory) = nameState(fd, pending.reservedDirectory),
                  isDirectory(finalDirectory), finalDirectory.st_dev == directoryInfo.st_dev, finalDirectory.st_ino == directoryInfo.st_ino,
                  case .existing(let finalPath) = QualifiedStorePathAdmission.inspectPath(
                    storeURL, under: URL(fileURLWithPath: support.path, isDirectory: true)),
                  finalPath == initialPath,
                  allocatedStoreMatches(finalPath, url: storeURL, support: support,
                                        privateFD: privateFD, name: pending.storeFileName),
                  Darwin.fsync(privateFD) == 0 else { return .unconfirmed }

            let record = FreshLocalCommittedRecord(version: 1, pending: pending,
                canonicalStorePath: finalPath.canonicalPath, fileDevice: finalPath.file.device,
                fileInode: finalPath.file.inode, fileBirthSeconds: finalPath.file.birthSeconds,
                fileBirthNanoseconds: finalPath.file.birthNanoseconds)
            guard let committedBytes = encoded(record),
                  pristine(proof, root: support, fd: fd, expectedPending: lease.exactPending,
                           allowedAllocation: (pending.reservedDirectory, directoryInfo)),
                  allocatedStoreMatches(finalPath, url: storeURL, support: support,
                                        privateFD: privateFD, name: pending.storeFileName),
                  writeExclusive(fd: fd, name: committedName, bytes: committedBytes),
                  pristine(proof, root: support, fd: fd, expectedPending: lease.exactPending,
                           allowedAllocation: (pending.reservedDirectory, directoryInfo),
                           expectedCommit: committedBytes),
                  allocatedStoreMatches(finalPath, url: storeURL, support: support,
                                        privateFD: privateFD, name: pending.storeFileName)
            else { return .unconfirmed }
            let pendingSHA256 = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: lease.exactPending))
            let committedSHA256 = FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: committedBytes))
            let success = FreshLocalSuccessfulCommit(lease: lease, record: record,
                committedBytes: committedBytes, directoryInfo: directoryInfo, container: container,
                pendingSHA256: pendingSHA256, committedSHA256: committedSHA256)
            return .committed(record, pendingSHA256: pendingSHA256, committedSHA256: committedSHA256,
                              success: success)
        } catch {
            // A partially created store or unknown save is retained. There is
            // no cleanup, recovery by pathname, or new identity allocation.
            return .unconfirmed
        }
    }

    /// Stage three, deliberately separate from complete(). Only a live successful
    /// result can authorize this immutable publication, never a decoded marker.
    /// Consumed even on refusal/uncertainty. No Settings/defaults/profile
    /// publication, startup routing, store reopen, migration or recovery here.
    static func publishSuccessful(_ result: FreshLocalCommitResult) -> FreshLocalPublicationResult {
        guard case .committed(let record, let pendingSHA256, let committedSHA256, let success) = result,
              success.consume() else { return .refused }
        let lease = success.lease
        let pending = lease.pending
        guard record == success.record, pendingSHA256 == success.pendingSHA256,
              committedSHA256 == success.committedSHA256,
              encoded(record) == success.committedBytes, encoded(pending) == lease.exactPending,
              FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: lease.exactPending)) == pendingSHA256,
              FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: success.committedBytes)) == committedSHA256,
              let support = root(lease.proof.appSupportRoot), support.path == lease.supportRoot,
              support.device == lease.supportDevice, support.inode == lease.supportInode,
              let fd = openRoot(support) else { return .refused }
        defer { _ = Darwin.close(fd) }
        let privateFD = pending.reservedDirectory.withCString {
            Darwin.openat(fd, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard privateFD >= 0 else { return .refused }
        defer { _ = Darwin.close(privateFD) }
        var openedDirectory = stat()
        let directoryInfo = success.directoryInfo
        guard Darwin.fstat(privateFD, &openedDirectory) == 0, isDirectory(openedDirectory),
              openedDirectory.st_dev == directoryInfo.st_dev, openedDirectory.st_ino == directoryInfo.st_ino,
              openedDirectory.st_birthtimespec.tv_sec == directoryInfo.st_birthtimespec.tv_sec,
              openedDirectory.st_birthtimespec.tv_nsec == directoryInfo.st_birthtimespec.tv_nsec,
              case .absent = nameState(fd, publicationName) else { return .refused }
        let storeURL = URL(fileURLWithPath: support.path + "/" + pending.reservedDirectory + "/" + pending.storeFileName)
        let path = success.record.originalOwnerBinding.path
        let publication = FreshLocalPublicationRecord(version: 1, committed: success.record,
            pendingSHA256: success.pendingSHA256, committedSHA256: success.committedSHA256)
        guard let bytes = encoded(publication) else { return .refused }

        // The original callback may have changed raw domains, created old
        // files, or replaced the new main DB. Check all metadata afterwards.
        // Reuse the retained actual container, never open a path as authority.
        func exactCurrent(_ expectedPublication: Data?) -> Bool {
            guard pristine(lease.proof, root: support, fd: fd, expectedPending: lease.exactPending,
                           allowedAllocation: (pending.reservedDirectory, directoryInfo),
                           expectedCommit: success.committedBytes, expectedPublication: expectedPublication),
                  allocatedStoreMatches(path, url: storeURL, support: support,
                                        privateFD: privateFD, name: pending.storeFileName),
                  success.container.configurations.count == 1,
                  let config = success.container.configurations.first,
                  !config.isStoredInMemoryOnly, config.url.standardizedFileURL.path == storeURL.standardizedFileURL.path
            else { return false }
            do {
                let context = ModelContext(success.container)
                context.autosaveEnabled = false
                let owners = try context.fetch(FetchDescriptor<QualifiedFavoriteLearnerRecord>())
                guard owners.count == 1, let owner = owners.first, owner.slot == 1,
                      owner.profileIDBytes == pending.scope.profileIDBytes,
                      owner.profileCreatedAtMs == pending.createdAtMs,
                      owner.incarnation == pending.incarnation,
                      try originallyEmpty(context, includingOwner: false),
                      rootMatches(support, fd: fd),
                      allocatedStoreMatches(path, url: storeURL, support: support,
                                            privateFD: privateFD, name: pending.storeFileName)
                else { return false }
                return true
            } catch { return false }
        }
        guard exactCurrent(nil) else { return .refused }
        guard writeExclusive(fd: fd, name: publicationName, bytes: bytes),
              exactCurrent(bytes) else { return .unconfirmed }
        // A surviving publication marker after an uncertain final check is
        // not an acknowledgement. Future durable publication consumer and
        // independently trusted success expectation remain separate gates.
        return .published(publication,
            publicationSHA256: FavoriteEntryFingerprint.hexDigest(SHA256.hash(data: bytes)))
    }
}
