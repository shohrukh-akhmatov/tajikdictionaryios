import Darwin
import Foundation

enum PreOpenStorageClassification: String, Equatable, Sendable {
    case pristine
    case legacyDetected
    case ambiguousSidecar
    case unreadable
}

enum PreOpenStoreKind: String, Equatable, Sendable {
    case defaultStore
    case profileScopedStore
    case hiddenDefaultStore
    case guestStore
    case otherSQLiteStore
}

struct PreOpenStoreEntry: Equatable, Sendable {
    let path: String
    let kind: PreOpenStoreKind
    let byteSize: Int64
    let presentSidecars: [String]
    let isSymlink: Bool
    let hardLinkCount: UInt64
}

struct PreOpenSidecarEntry: Equatable, Sendable {
    let path: String
    let suffix: String
    let expectedMainPath: String
    let isOrphan: Bool
    let isSymlink: Bool
}

enum PreOpenLegacyBackupVersion: String, Equatable, Sendable {
    case absent
    case v1
    case v2

    init(_ preflight: FavoritesBackupImportPreflight.LegacyVersion) {
        switch preflight {
        case .absent: self = .absent
        case .v1: self = .v1
        case .v2: self = .v2
        }
    }
}

enum PreOpenBackupKind: Equatable, Sendable {
    case legacyArray
    case legacySingleV1V2(version: PreOpenLegacyBackupVersion)
    case legacyProfilesV1(version: PreOpenLegacyBackupVersion)
    case qualifiedV3
    case malformedOrAmbiguous
    case oversized
    case unreadable
}

struct PreOpenBackupEntry: Equatable, Sendable {
    let path: String
    let kind: PreOpenBackupKind
    let byteSize: Int64
    let isSymlink: Bool
}

/// Strictly read-only pre-open snapshot of local storage before any SwiftData
/// `ModelContainer` is created or opened. Never migrates, deletes, remaps IDs,
/// modifies raw backup files, or reads binding records.
struct PreOpenStorageInventory: Equatable, Sendable {
    let classification: PreOpenStorageClassification
    let scannedAt: Date
    let appSupportPath: String?
    let documentsPath: String?
    let backupPaths: [String]
    let legacyStores: [PreOpenStoreEntry]
    let sidecars: [PreOpenSidecarEntry]
    let orphanSidecars: [PreOpenSidecarEntry]
    let opaqueLegacyBackupFiles: [PreOpenBackupEntry]
    let qualifiedBackupFiles: [PreOpenBackupEntry]
    let freshRegistrationMarkers: [String]
    let ambiguousEntries: [String]
    let unreadablePaths: [String]

    var hasAnyLegacyData: Bool {
        !legacyStores.isEmpty || !opaqueLegacyBackupFiles.isEmpty || !freshRegistrationMarkers.isEmpty
    }

    var canAssumePristineInstall: Bool {
        classification == .pristine
            && !hasAnyLegacyData
            && orphanSidecars.isEmpty
            && ambiguousEntries.isEmpty
            && unreadablePaths.isEmpty
    }
}

enum PreOpenLegacyInventory {
    static let sidecarSuffixes = ["-wal", "-shm", "-journal"]
    private static let storeExtensions = [".store", ".sqlite", ".sqlite3", ".db"]
    private static let maxScanDepth = 4
    private static let maxFilesPerDirectory = 2_000
    private static let markerNames: Set<String> = [
        FreshLocalRegistration.pendingName.lowercased(),
        FreshLocalRegistration.committedName.lowercased(),
        FreshLocalRegistration.publicationName.lowercased(),
    ]

    private enum StatOutcome {
        case found(stat)
        case absent
        case failed
    }

    private static func lstatPath(_ path: String) -> StatOutcome {
        var info = stat()
        let rc = path.withCString { Darwin.lstat($0, &info) }
        if rc == 0 { return .found(info) }
        return errno == ENOENT ? .absent : .failed
    }

    private static func isDirectory(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
    }

    private static func isRegularFile(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }

    private static func isSymlink(_ info: stat) -> Bool {
        (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK)
    }

    private static func sidecarSplit(for fileName: String) -> (base: String, suffix: String)? {
        let lower = fileName.lowercased()
        for suffix in sidecarSuffixes where lower.hasSuffix(suffix) {
            let baseCount = fileName.count - suffix.count
            guard baseCount > 0 else { return nil }
            let base = String(fileName.prefix(baseCount))
            return (base, suffix)
        }
        return nil
    }

    private static func isStoreFileName(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return storeExtensions.contains(where: { lower.hasSuffix($0) })
    }

    private static func isMarkerName(_ fileName: String) -> Bool {
        let lower = fileName.lowercased()
        return markerNames.contains(lower)
            || lower.hasPrefix(FreshLocalRegistration.privateDirectoryPrefix.lowercased())
            || lower.hasPrefix("jahonfreshregistration-")
            || lower.hasPrefix("jahonfreshlocal-")
    }

    private static func isBackupCandidateName(_ fileName: String, inBackupDirectory: Bool) -> Bool {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".json") { return true }
        if inBackupDirectory && (lower.contains("backup") || lower.contains("favorites") || lower.contains("profiles")) {
            return true
        }
        return false
    }

    private static func classifyStoreKind(fileName: String, relativePath: String) -> PreOpenStoreKind {
        let lower = fileName.lowercased()
        if lower.hasPrefix(".") && (lower.contains("default") || isStoreFileName(lower)) {
            return .hiddenDefaultStore
        }
        if lower.contains("guest") {
            return .guestStore
        }
        if lower == "default.store" || lower == "default.sqlite" || lower == "default.sqlite3" {
            return .defaultStore
        }
        if lower == "learning_default.store" || lower.hasPrefix("learning_") {
            return .profileScopedStore
        }
        if relativePath.lowercased().contains("/learning/") && isStoreFileName(lower) {
            return .profileScopedStore
        }
        return .otherSQLiteStore
    }

    private static func readRegularFileBounded(path: String, info: stat) -> Data? {
        guard isRegularFile(info),
              info.st_nlink == 1,
              info.st_size >= 0,
              info.st_size <= Int64(FavoritesBackupImportPreflight.maxBytes)
        else { return nil }
        let fd = path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }
        var opened = stat()
        guard Darwin.fstat(fd, &opened) == 0,
              isRegularFile(opened),
              opened.st_nlink == 1,
              opened.st_dev == info.st_dev,
              opened.st_ino == info.st_ino,
              opened.st_size == info.st_size
        else { return nil }
        let count = Int(opened.st_size)
        guard count > 0 else { return Data() }
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let remaining = count - offset
            let n = buffer.withUnsafeMutableBytes {
                Darwin.read(fd, $0.baseAddress!.advanced(by: offset), remaining)
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            offset += n
        }
        return Data(buffer)
    }

    /// Scans the default iOS storage roots strictly read-only without creating
    /// any directory or opening any SwiftData `ModelContainer`.
    static func scanDefault(
        fileManager: FileManager = .default,
        now: Date = .now
    ) -> PreOpenStorageInventory {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
        var backupDirs: [URL] = []
        if let appSupport {
            backupDirs.append(appSupport.appendingPathComponent("TajikDictionary/Backups", isDirectory: true))
        }
        if let documents {
            backupDirs.append(documents.appendingPathComponent("Backups", isDirectory: true))
        }
        return scan(
            appSupportDirectory: appSupport,
            documentsDirectory: documents,
            backupDirectories: backupDirs,
            fileManager: fileManager,
            now: now
        )
    }

    /// Performs a read-only pre-open inventory across app support, documents,
    /// and backup directories without creating or opening any store.
    static func scan(
        appSupportDirectory: URL?,
        documentsDirectory: URL?,
        backupDirectories: [URL] = [],
        fileManager: FileManager = .default,
        now: Date = .now
    ) -> PreOpenStorageInventory {
        var legacyStores: [PreOpenStoreEntry] = []
        var sidecars: [PreOpenSidecarEntry] = []
        var orphanSidecars: [PreOpenSidecarEntry] = []
        var opaqueLegacyBackupFiles: [PreOpenBackupEntry] = []
        var qualifiedBackupFiles: [PreOpenBackupEntry] = []
        var freshRegistrationMarkers: [String] = []
        var ambiguousEntries: [String] = []
        var unreadablePaths: [String] = []
        var visitedDirs = Set<String>()
        var visitedFiles = Set<String>()

        func inspectBackupFile(path: String, info: stat) {
            guard visitedFiles.insert(path).inserted else { return }
            let size = Int64(max(0, info.st_size))
            if isSymlink(info) {
                ambiguousEntries.append(path)
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .malformedOrAmbiguous, byteSize: size, isSymlink: true)
                )
                return
            }
            guard isRegularFile(info) else {
                unreadablePaths.append(path)
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .unreadable, byteSize: size, isSymlink: false)
                )
                return
            }
            if info.st_nlink != 1 {
                ambiguousEntries.append(path)
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .malformedOrAmbiguous, byteSize: size, isSymlink: false)
                )
                return
            }
            if size > Int64(FavoritesBackupImportPreflight.maxBytes) {
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .oversized, byteSize: size, isSymlink: false)
                )
                return
            }
            guard let data = readRegularFileBounded(path: path, info: info) else {
                unreadablePaths.append(path)
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .unreadable, byteSize: size, isSymlink: false)
                )
                return
            }
            // Inspect via the strict preflight only; never decode with the permissive
            // legacy decoder, mutate, or remap numeric IDs.
            switch FavoritesBackupImportPreflight.inspect(data) {
            case .qualified:
                qualifiedBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .qualifiedV3, byteSize: size, isSymlink: false)
                )
            case .legacyUnresolved(let legacyKind, _):
                let kind: PreOpenBackupKind
                switch legacyKind {
                case .favoritesArray:
                    kind = .legacyArray
                case .singleV1V2(let version):
                    kind = .legacySingleV1V2(version: PreOpenLegacyBackupVersion(version))
                case .profilesV1(let version):
                    kind = .legacyProfilesV1(version: PreOpenLegacyBackupVersion(version))
                }
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: kind, byteSize: size, isSymlink: false)
                )
            case .refused(.tooLarge):
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .oversized, byteSize: size, isSymlink: false)
                )
            case .refused:
                ambiguousEntries.append(path)
                opaqueLegacyBackupFiles.append(
                    PreOpenBackupEntry(path: path, kind: .malformedOrAmbiguous, byteSize: size, isSymlink: false)
                )
            }
        }

        func scanDirectory(
            _ directoryURL: URL,
            rootPath: String,
            depth: Int,
            treatAsBackupDirectory: Bool,
            recurseAllSubdirectories: Bool,
            allowedSubdirectoryNames: Set<String>? = nil
        ) {
            guard depth <= maxScanDepth else {
                unreadablePaths.append(directoryURL.path)
                return
            }
            guard directoryURL.isFileURL else {
                unreadablePaths.append(directoryURL.absoluteString)
                return
            }
            let dirPath = directoryURL.standardizedFileURL.path
            switch lstatPath(dirPath) {
            case .absent:
                return
            case .failed:
                unreadablePaths.append(dirPath)
                return
            case .found(let dirInfo):
                if isSymlink(dirInfo) || !isDirectory(dirInfo) {
                    unreadablePaths.append(dirPath)
                    return
                }
            }
            let resolvedKey = directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
            guard visitedDirs.insert(resolvedKey).inserted else { return }

            let names: [String]
            do {
                names = try fileManager.contentsOfDirectory(atPath: dirPath).sorted()
            } catch {
                unreadablePaths.append(dirPath)
                return
            }
            if names.count > maxFilesPerDirectory {
                unreadablePaths.append(dirPath)
                return
            }

            // Detect case-insensitive filename collisions on store/sidecar/marker names.
            var foldedBuckets: [String: [String]] = [:]
            for name in names {
                let lower = name.lowercased()
                if isStoreFileName(lower) || sidecarSplit(for: name) != nil || isMarkerName(name) || isBackupCandidateName(name, inBackupDirectory: treatAsBackupDirectory) {
                    foldedBuckets[lower, default: []].append(name)
                }
            }
            for (_, bucket) in foldedBuckets where bucket.count > 1 {
                for name in bucket.sorted() {
                    ambiguousEntries.append(dirPath + "/" + name)
                }
            }

            var mainStoreNames = Set<String>()
            var sidecarMap: [String: [PreOpenSidecarEntry]] = [:]
            var pendingSubdirs: [(url: URL, name: String, isBackup: Bool)] = []

            for name in names {
                let fullPath = dirPath + "/" + name
                let lower = name.lowercased()
                guard case .found(let info) = lstatPath(fullPath) else {
                    unreadablePaths.append(fullPath)
                    continue
                }

                if isMarkerName(name) {
                    freshRegistrationMarkers.append(fullPath)
                    if isSymlink(info) || (!isRegularFile(info) && !isDirectory(info)) {
                        ambiguousEntries.append(fullPath)
                    }
                    continue
                }

                if let split = sidecarSplit(for: name) {
                    if isSymlink(info) || !isRegularFile(info) || info.st_nlink != 1 {
                        ambiguousEntries.append(fullPath)
                    }
                    let expectedMainPath = dirPath + "/" + split.base
                    let entry = PreOpenSidecarEntry(
                        path: fullPath,
                        suffix: split.suffix,
                        expectedMainPath: expectedMainPath,
                        isOrphan: false,
                        isSymlink: isSymlink(info)
                    )
                    sidecarMap[split.base.lowercased(), default: []].append(entry)
                    continue
                }

                if isStoreFileName(lower) {
                    mainStoreNames.insert(lower)
                    continue
                }

                if isBackupCandidateName(name, inBackupDirectory: treatAsBackupDirectory) && !isDirectory(info) {
                    inspectBackupFile(path: fullPath, info: info)
                    continue
                }

                if isSymlink(info) {
                    if recurseAllSubdirectories
                        || (allowedSubdirectoryNames?.contains(lower) == true)
                        || isStoreFileName(lower)
                        || sidecarSplit(for: name) != nil
                        || isMarkerName(name)
                    {
                        ambiguousEntries.append(fullPath)
                    }
                    continue
                }

                if isDirectory(info) {
                    if recurseAllSubdirectories {
                        let isBackupChild = treatAsBackupDirectory || lower == "backups"
                        pendingSubdirs.append((URL(fileURLWithPath: fullPath, isDirectory: true), name, isBackupChild))
                    } else if let allowed = allowedSubdirectoryNames, allowed.contains(lower) {
                        let isBackupChild = treatAsBackupDirectory || lower == "backups"
                        pendingSubdirs.append((URL(fileURLWithPath: fullPath, isDirectory: true), name, isBackupChild))
                    }
                }
            }

            // Record main stores alongside any matching sidecars.
            for name in names {
                let lower = name.lowercased()
                guard isStoreFileName(lower), sidecarSplit(for: name) == nil else { continue }
                let fullPath = dirPath + "/" + name
                guard visitedFiles.insert(fullPath).inserted else { continue }
                guard case .found(let info) = lstatPath(fullPath) else {
                    unreadablePaths.append(fullPath)
                    continue
                }
                let matchedSidecars = (sidecarMap[lower] ?? []).map(\.suffix).sorted()
                let symlink = isSymlink(info)
                let linkCount = UInt64(max(0, info.st_nlink))
                if symlink || !isRegularFile(info) || info.st_nlink != 1 {
                    ambiguousEntries.append(fullPath)
                }
                let relative = fullPath.hasPrefix(rootPath)
                    ? String(fullPath.dropFirst(rootPath.count))
                    : name
                legacyStores.append(
                    PreOpenStoreEntry(
                        path: fullPath,
                        kind: classifyStoreKind(fileName: name, relativePath: relative),
                        byteSize: Int64(max(0, info.st_size)),
                        presentSidecars: matchedSidecars,
                        isSymlink: symlink,
                        hardLinkCount: linkCount
                    )
                )
            }

            // Classify sidecars as attached or orphan.
            for (baseLower, entries) in sidecarMap.sorted(by: { $0.key < $1.key }) {
                let orphan = !mainStoreNames.contains(baseLower)
                for entry in entries.sorted(by: { $0.path < $1.path }) {
                    let resolved = PreOpenSidecarEntry(
                        path: entry.path,
                        suffix: entry.suffix,
                        expectedMainPath: entry.expectedMainPath,
                        isOrphan: orphan,
                        isSymlink: entry.isSymlink
                    )
                    sidecars.append(resolved)
                    if orphan {
                        orphanSidecars.append(resolved)
                        ambiguousEntries.append(resolved.path)
                    }
                }
            }

            for child in pendingSubdirs {
                let nextAllowed: Set<String>? = (child.name.lowercased() == "tajikdictionary")
                    ? ["learning", "backups"]
                    : nil
                scanDirectory(
                    child.url,
                    rootPath: rootPath,
                    depth: depth + 1,
                    treatAsBackupDirectory: child.isBackup,
                    recurseAllSubdirectories: child.name.lowercased() == "learning" || child.isBackup,
                    allowedSubdirectoryNames: nextAllowed
                )
            }
        }

        if let appSupportDirectory {
            let rootPath = appSupportDirectory.standardizedFileURL.path
            scanDirectory(
                appSupportDirectory,
                rootPath: rootPath,
                depth: 0,
                treatAsBackupDirectory: false,
                recurseAllSubdirectories: false,
                allowedSubdirectoryNames: ["tajikdictionary"]
            )
        } else {
            unreadablePaths.append("<missing:applicationSupportDirectory>")
        }

        if let documentsDirectory {
            let docPath = documentsDirectory.standardizedFileURL.path
            scanDirectory(
                documentsDirectory,
                rootPath: docPath,
                depth: 0,
                treatAsBackupDirectory: false,
                recurseAllSubdirectories: false,
                allowedSubdirectoryNames: ["backups"]
            )
        }

        var normalizedBackupPaths: [String] = []
        for dir in backupDirectories {
            let path = dir.standardizedFileURL.path
            normalizedBackupPaths.append(path)
            scanDirectory(
                dir,
                rootPath: path,
                depth: 0,
                treatAsBackupDirectory: true,
                recurseAllSubdirectories: true
            )
        }

        legacyStores.sort { $0.path < $1.path }
        sidecars.sort { $0.path < $1.path }
        orphanSidecars.sort { $0.path < $1.path }
        opaqueLegacyBackupFiles.sort { $0.path < $1.path }
        qualifiedBackupFiles.sort { $0.path < $1.path }
        freshRegistrationMarkers = Array(Set(freshRegistrationMarkers)).sorted()
        ambiguousEntries = Array(Set(ambiguousEntries)).sorted()
        unreadablePaths = Array(Set(unreadablePaths)).sorted()

        let classification: PreOpenStorageClassification
        if !unreadablePaths.isEmpty {
            classification = .unreadable
        } else if !orphanSidecars.isEmpty || !ambiguousEntries.isEmpty {
            classification = .ambiguousSidecar
        } else if !legacyStores.isEmpty || !opaqueLegacyBackupFiles.isEmpty || !freshRegistrationMarkers.isEmpty {
            classification = .legacyDetected
        } else {
            classification = .pristine
        }

        return PreOpenStorageInventory(
            classification: classification,
            scannedAt: now,
            appSupportPath: appSupportDirectory?.standardizedFileURL.path,
            documentsPath: documentsDirectory?.standardizedFileURL.path,
            backupPaths: Array(Set(normalizedBackupPaths)).sorted(),
            legacyStores: legacyStores,
            sidecars: sidecars,
            orphanSidecars: orphanSidecars,
            opaqueLegacyBackupFiles: opaqueLegacyBackupFiles,
            qualifiedBackupFiles: qualifiedBackupFiles,
            freshRegistrationMarkers: freshRegistrationMarkers,
            ambiguousEntries: ambiguousEntries,
            unreadablePaths: unreadablePaths
        )
    }

    /// Strictly fails closed: denies v1/v2 auto-merge, legacy stores, ambiguous
    /// or unreadable inventories, unverified backup proof, missing owner match,
    /// or unverified fresh readback.
    static func canAuthorizeV3QualifiedRestore(
        inventory: PreOpenStorageInventory,
        backupProofVerified: Bool,
        sameOwnerMatched: Bool,
        freshReadbackVerified: Bool
    ) -> Bool {
        guard inventory.classification == .pristine,
              inventory.legacyStores.isEmpty,
              inventory.opaqueLegacyBackupFiles.isEmpty,
              inventory.orphanSidecars.isEmpty,
              inventory.freshRegistrationMarkers.isEmpty,
              inventory.ambiguousEntries.isEmpty,
              inventory.unreadablePaths.isEmpty,
              backupProofVerified,
              sameOwnerMatched,
              freshReadbackVerified
        else { return false }
        return true
    }
}
