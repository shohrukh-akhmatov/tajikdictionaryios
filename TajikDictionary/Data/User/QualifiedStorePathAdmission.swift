import Darwin
import Foundation
import SwiftData

struct QualifiedStoreRegistryIdentity: Equatable {
    let id: String
    let role: String
    let createdAtMs: Int64
}

struct QualifiedStoreCachedConfiguration: Equatable {
    let profileID: String
    let containerID: ObjectIdentifier
    let url: URL?
    let persistent: Bool
}

/// Raw defaults and already cached configurations only; never calls the
/// permissive active-profile resolver or opens a new ModelContainer.
struct QualifiedStoreRegistrationObservation: Equatable {
    let settingsID: ObjectIdentifier
    let rawProfiles: Data?
    let rawActiveID: String?
    let observedProfiles: [LearnerProfile]
    let observedActiveID: String
    let activation: UUID
    let applicationSupportRoot: URL?
    let cached: [QualifiedStoreCachedConfiguration]
}

/// Metadata of a currently observed regular file, not its learning contents.
/// Birth time reduces inode-reuse ambiguity; this still does not prove the
/// cached SwiftData handle's open-file descriptor across replacement.
struct QualifiedStoreFileIdentity: Equatable {
    let device: Int64
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanoseconds: Int64
}

struct QualifiedStorePathStamp: Equatable {
    let canonicalPath: String
    let file: QualifiedStoreFileIdentity

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.canonicalPath.utf8.elementsEqual(rhs.canonicalPath.utf8) && lhs.file == rhs.file
    }
}

enum QualifiedStorePathObservation: Equatable {
    case existing(QualifiedStorePathStamp)
    // Absence is not proof of a pristine new learner: a prior store could
    // have been removed. A trusted fresh path allocation is a separate gate.
    case absentWithoutProvenance(canonicalPath: String)
    case unavailable
}

/// Must originate from independently verified immutable original-owner
/// registration. No historical or fresh binding producer is implemented.
/// Merely comparing current profile fields, path, or a Boolean is insufficient.
struct QualifiedStoreOriginalOwnerBinding: Equatable {
    let scope: QualifiedFavoriteStoreScope
    let path: QualifiedStorePathStamp
}

struct QualifiedStoreRegistrationReceipt: Equatable {
    let origin: QualifiedFavoriteMountedStoreOrigin
    let binding: QualifiedStoreOriginalOwnerBinding
}

enum QualifiedStorePathAdmission {
    private static func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    private static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func safeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
            name.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46
            }
    }

    /// Exact persisted registry rows, not synthesized defaults. A raw missing,
    /// invalid, duplicated, or dangling active ID never becomes the default.
    static func registeredIdentities(_ observation: QualifiedStoreRegistrationObservation)
        -> (rows: [QualifiedStoreRegistryIdentity], active: QualifiedStoreRegistryIdentity)? {
        guard let data = observation.rawProfiles,
              let rows = FavoritesBackupImportPreflight.strictStoreRegistryIdentities(data),
              let rawActive = observation.rawActiveID,
              sameBytes(rawActive, observation.observedActiveID),
              rows.count == observation.observedProfiles.count else { return nil }
        var ids = Set<String>()
        var folded = Set<String>()
        for (raw, observed) in zip(rows, observation.observedProfiles) {
            guard safeID(raw.id), ids.insert(raw.id).inserted, folded.insert(raw.id.lowercased()).inserted,
                  sameBytes(raw.id, observed.id), sameBytes(raw.role, observed.kind.rawValue),
                  raw.createdAtMs == observed.createdAtMs else { return nil }
        }
        guard let active = rows.first(where: { sameBytes($0.id, rawActive) }) else { return nil }
        return (rows, active)
    }

    private enum Metadata {
        case present(stat)
        case absent
        case unknown
    }

    private static func metadata(_ path: String) -> Metadata {
        var info = stat()
        let result = path.withCString { Darwin.lstat($0, &info) }
        if result == 0 { return .present(info) }
        return errno == ENOENT ? .absent : .unknown
    }

    private static func isDirectory(_ info: stat) -> Bool {
        info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    private static func fileIdentity(_ info: stat) -> QualifiedStoreFileIdentity? {
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_nlink == 1, info.st_ino > 0, info.st_birthtimespec.tv_sec > 0,
              (0..<1_000_000_000).contains(info.st_birthtimespec.tv_nsec) else { return nil }
        return .init(device: Int64(info.st_dev), inode: UInt64(info.st_ino),
                     birthSeconds: Int64(info.st_birthtimespec.tv_sec),
                     birthNanoseconds: Int64(info.st_birthtimespec.tv_nsec))
    }

    private enum ExactName {
        case exact
        case absent
        case ambiguous
    }

    // Only inspect entry names in the exact parent being checked, never open
    // the database or read other learners' contents. Detect case aliases even
    // on a case-sensitive development volume.
    private static func exactName(_ name: String, in directory: String) -> ExactName {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return .ambiguous }
        let locale = Locale(identifier: "en_US_POSIX")
        let folded = name.folding(options: [.caseInsensitive], locale: locale)
        let matches = names.filter { $0.folding(options: [.caseInsensitive], locale: locale) == folded }
        if matches.isEmpty { return .absent }
        return matches.count == 1 && sameBytes(matches[0], name) ? .exact : .ambiguous
    }

    private static func sidecarsSafe(main: String, parent: String,
                                     name: String, existingDevice: Int64?) -> Bool {
        for suffix in ["-wal", "-shm", "-journal"] {
            let sideName = name + suffix
            let sidePath = main + suffix
            switch (exactName(sideName, in: parent), metadata(sidePath)) {
            case (.absent, .absent):
                continue
            case (.exact, .present(let info)):
                guard let device = existingDevice, let identity = fileIdentity(info), identity.device == device
                else { return false }
            default:
                return false
            }
        }
        return true
    }

    /// Inspect actual path metadata under the trusted app-support root. System
    /// root aliases (e.g. /var -> /private/var) are resolved once; no symlink or
    /// case/lexical alias is accepted beneath that trusted root.
    /// No open, create, move, delete, migration or inferred pristine history.
    static func inspectPath(_ candidate: URL, under root: URL) -> QualifiedStorePathObservation {
        guard candidate.isFileURL, root.isFileURL,
              candidate.query == nil, candidate.fragment == nil,
              sameBytes(candidate.path, candidate.standardizedFileURL.path) else { return .unavailable }
        let rawRoot = root.standardizedFileURL.path
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard !resolvedRoot.isEmpty, resolvedRoot != "/",
              case .present(let rootInfo) = metadata(resolvedRoot), isDirectory(rootInfo)
        else { return .unavailable }
        let rawCandidate = Array(candidate.path.utf8)
        let resolvedPrefix = Array((resolvedRoot + "/").utf8)
        let rawPrefix = Array((rawRoot + "/").utf8)
        let prefixLength: Int
        if rawCandidate.starts(with: resolvedPrefix) { prefixLength = resolvedPrefix.count }
        else if rawCandidate.starts(with: rawPrefix) { prefixLength = rawPrefix.count }
        else { return .unavailable }
        guard let relativePath = String(bytes: rawCandidate.dropFirst(prefixLength), encoding: .utf8)
        else { return .unavailable }
        let relative = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = relative.last, relative.allSatisfy(safeComponent), relative.count <= 32
        else { return .unavailable }

        var parent = resolvedRoot
        for part in relative.dropLast() {
            guard case .exact = exactName(part, in: parent) else { return .unavailable }
            parent += "/" + part
            guard case .present(let info) = metadata(parent), isDirectory(info) else { return .unavailable }
        }
        let main = parent + "/" + name
        switch (exactName(name, in: parent), metadata(main)) {
        case (.absent, .absent):
            guard sidecarsSafe(main: main, parent: parent, name: name, existingDevice: nil),
                  case .absent = metadata(main), case .absent = exactName(name, in: parent)
            else { return .unavailable }
            return .absentWithoutProvenance(canonicalPath: main)
        case (.exact, .present(let info)):
            guard let identity = fileIdentity(info),
                  sameBytes(candidate.resolvingSymlinksInPath().path, main),
                  sidecarsSafe(main: main, parent: parent, name: name, existingDevice: identity.device),
                  case .present(let after) = metadata(main), fileIdentity(after) == identity,
                  case .exact = exactName(name, in: parent)
            else { return .unavailable }
            return .existing(.init(canonicalPath: main, file: identity))
        default:
            return .unavailable
        }
    }

    private static func expectedNonDefaultPath(root: URL, id: String) -> String {
        root.standardizedFileURL.resolvingSymlinksInPath().path +
            "/TajikDictionary/learning/learning_\(id).store"
    }

    /// Pure admission on an observed registry, exact currently cached
    /// configuration and separately trusted immutable binding. A legacy
    /// default path is never inferred. Other cached profiles must not alias
    /// this path, container or actual file identity.
    static func evaluate(
        _ observation: QualifiedStoreRegistrationObservation,
        expectedOrigin: QualifiedFavoriteMountedStoreOrigin,
        binding: QualifiedStoreOriginalOwnerBinding?
    ) -> QualifiedStoreRegistrationReceipt? {
        guard let binding, let registry = registeredIdentities(observation),
              let root = observation.applicationSupportRoot,
              observation.settingsID == expectedOrigin.settingsID,
              observation.activation == expectedOrigin.activation,
              Data(registry.active.id.utf8) == expectedOrigin.profileIDBytes,
              registry.active.createdAtMs == expectedOrigin.profileCreatedAtMs,
              registry.active.role == expectedOrigin.role,
              binding.scope.profileIDBytes == expectedOrigin.profileIDBytes,
              binding.scope.profileCreatedAtMs == expectedOrigin.profileCreatedAtMs,
              QualifiedFavoriteOperationCodec.canonicalUUID(binding.scope.incarnation)
        else { return nil }
        let selected = observation.cached.filter { sameBytes($0.profileID, registry.active.id) }
        guard selected.count == 1, let current = selected.first, current.persistent,
              current.containerID == expectedOrigin.containerID, let url = current.url,
              case .existing(let path) = inspectPath(url, under: root),
              path == binding.path else { return nil }

        // The legacy non-default path derivation is safe only for the raw
        // ASCII IDs already validated above. The default path requires the
        // independent explicit binding, not an assumed default.store.
        if registry.active.id != LearnerProfile.defaultProfileId {
            guard sameBytes(path.canonicalPath, expectedNonDefaultPath(root: root, id: registry.active.id))
            else { return nil }
        }
        // A different derived filename is not proof of a different store.
        // An uncached peer might be a symlink to this very inode, and opening
        // it later through the legacy path would cross learners. Inspect only
        // known paths, without opening or creating any peer container.
        for other in registry.rows where other.id != registry.active.id {
            if other.id == LearnerProfile.defaultProfileId {
                // The implicit default URL cannot be derived. If it is not
                // already cached, its actual path is unknown; fail closed.
                guard observation.cached.contains(where: { sameBytes($0.profileID, other.id) })
                else { return nil }
                continue
            }
            let expected = expectedNonDefaultPath(root: root, id: other.id)
            guard path.canonicalPath.lowercased() != expected.lowercased() else { return nil }
            switch inspectPath(URL(fileURLWithPath: expected), under: root) {
            case .existing(let otherPath):
                guard otherPath.canonicalPath.lowercased() != path.canonicalPath.lowercased(),
                      otherPath.file != path.file else { return nil }
            case .absentWithoutProvenance(let absentPath):
                // Absence proves only present noncollision, never a pristine
                // future learner or permission to allocate that path.
                guard absentPath.lowercased() != path.canonicalPath.lowercased() else { return nil }
            case .unavailable:
                return nil
            }
        }
        var cachedIDs = Set<String>()
        for item in observation.cached {
            guard cachedIDs.insert(item.profileID).inserted,
                  registry.rows.contains(where: { sameBytes($0.id, item.profileID) })
            else { return nil }
            if sameBytes(item.profileID, registry.active.id) { continue }
            guard item.persistent, item.containerID != current.containerID, let otherURL = item.url,
                  case .existing(let otherPath) = inspectPath(otherURL, under: root),
                  otherPath.canonicalPath.lowercased() != path.canonicalPath.lowercased(),
                  otherPath.file != path.file else { return nil }
        }
        return .init(origin: expectedOrigin, binding: binding)
    }

    /// Future mounted adapter. Checks only the already registered current
    /// container and its existing additive owner row, not a lazy store open.
    /// No current caller can create the required trusted historical binding.
    /// Actual handle continuity and writer/restore gates remain unverified.
    @MainActor
    static func admitExisting(
        settings: SettingsStore, context: ModelContext, mountedOrigin: SavedWordProfileOrigin?,
        expectedOrigin: QualifiedFavoriteMountedStoreOrigin, binding: QualifiedStoreOriginalOwnerBinding?
    ) -> QualifiedStoreRegistrationReceipt? {
        guard QualifiedFavoriteMountedStoreOrigin.capture(settings: settings, context: context,
                    mountedOrigin: mountedOrigin) == expectedOrigin,
              ObjectIdentifier(context) == expectedOrigin.contextID, !context.hasChanges,
              context.container.schema.entitiesByName["QualifiedFavoriteLearnerRecord"] != nil
        else { return nil }
        let observed = settings.qualifiedStoreRegistrationObservation()
        guard let receipt = evaluate(observed, expectedOrigin: expectedOrigin, binding: binding) else { return nil }
        // Existing cached container only, in a read-only sibling. No save or
        // reconciliation; an absent/malformed row cannot initialize ownership.
        let readback = ModelContext(context.container)
        readback.autosaveEnabled = false
        var query = FetchDescriptor<QualifiedFavoriteLearnerRecord>()
        query.fetchLimit = 2
        guard let owners = try? readback.fetch(query), owners.count == 1, let owner = owners.first,
              owner.slot == 1, owner.profileIDBytes == receipt.binding.scope.profileIDBytes,
              owner.profileCreatedAtMs == receipt.binding.scope.profileCreatedAtMs,
              owner.incarnation == receipt.binding.scope.incarnation,
              QualifiedFavoriteMountedStoreOrigin.capture(settings: settings, context: context,
                    mountedOrigin: mountedOrigin) == expectedOrigin,
              !context.hasChanges,
              settings.qualifiedStoreRegistrationObservation() == observed,
              evaluate(observed, expectedOrigin: expectedOrigin, binding: binding) == receipt
        else { return nil }
        return receipt
    }
}
