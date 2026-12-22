import CryptoKit
import Foundation

/// Same-package only. Numeric entry IDs and matching visible strings do not
/// establish identity across dictionary revisions.
struct QualifiedFavoriteIdentity: Equatable, Sendable {
    let packageSha256: String
    let entryID: Int64
    let rowFingerprint: String
}

/// A current same-package canonical selection, not any persistent row or owner authority.
struct QualifiedFavoriteSnapshotProof: Sendable {
    let identity: QualifiedFavoriteIdentity
    let lang: String
    let headword: String
    let preview: String
    let previewTarget: String
    let mode: DictionaryMode
}

/// Strict raw SQLite display projection, deliberately not a package qualification.
struct QualifiedFavoriteSnapshotFields: Sendable {
    let lang: String
    let headword: String
    let preview: String
    let previewTarget: String

    static func validRequiredText(_ value: String) -> Bool {
        // Match the v3 backup snapshot bound and explicit shared Unicode White_Space
        // policy; never trim or normalize an accepted raw value.
        guard value.utf8.count <= 65_536, !value.utf8.contains(0) else { return false }
        return value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
                 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                return false
            default:
                return true
            }
        }
    }

    func matchesDisplayed(lang: String, headword: String, preview: String) -> Bool {
        self.lang.utf8.elementsEqual(lang.utf8) &&
            self.headword.utf8.elementsEqual(headword.utf8) &&
            self.preview.utf8.elementsEqual(preview.utf8)
    }
}

enum FavoriteEntryFingerprint {
    struct Entry {
        let id: Int64
        let lang: String
        let headword: String
        let pos: String?
    }

    struct Relation {
        let id: Int64
        let targetID: Int64
        let lang: String
        let headword: String
        let pos: String?
        let position: Int64
        let note: String?
    }

    static let maxSafeInteger: Int64 = 9_007_199_254_740_991
    private static let languages: Set<String> = ["tg", "ru", "en", "uz"]

    static func isValidID(_ id: Int64) -> Bool { id > 0 && id <= maxSafeInteger }

    private static func validText(_ value: String?) -> Bool {
        value.map { !$0.utf8.contains(0) } ?? true
    }

    private static func nonblank(_ value: String) -> Bool {
        validText(value) && value.utf8.contains { byte in
            byte != 0x20 && !(0x09...0x0D).contains(byte)
        }
    }

    static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    static func make(entry: Entry, relations: [Relation]) -> String? {
        guard isValidID(entry.id), languages.contains(entry.lang), nonblank(entry.headword),
              validText(entry.pos), !relations.isEmpty else { return nil }
        var bytes = Data()
        func append(_ value: String?) {
            guard let value else {
                bytes.append(contentsOf: "-1:".utf8)
                return
            }
            let raw = Array(value.utf8)
            bytes.append(contentsOf: "\(raw.count):".utf8)
            bytes.append(contentsOf: raw)
        }
        append("jahon-favorite-identity-v1")
        append(String(entry.id))
        append(entry.lang)
        append(entry.headword)
        append(entry.pos)
        append(String(relations.count))
        var priorID: Int64 = 0
        var targets = Set<Int64>()
        for relation in relations {
            guard isValidID(relation.id), relation.id > priorID, isValidID(relation.targetID),
                  targets.insert(relation.targetID).inserted, languages.contains(relation.lang),
                  nonblank(relation.headword), validText(relation.pos), validText(relation.note),
                  relation.position >= 0, relation.position <= maxSafeInteger else { return nil }
            priorID = relation.id
            append(String(relation.id))
            append(String(relation.targetID))
            append(relation.lang)
            append(relation.headword)
            append(relation.pos)
            append(String(relation.position))
            append(relation.note)
        }
        return hexDigest(SHA256.hash(data: bytes))
    }
}

/// File metadata is a revocation check, not the content digest. Only an
/// immutable installed bundle can qualify; custom dictionary URLs cannot.
struct FavoritePackageFileStamp: Equatable {
    let fileNumber: UInt64
    let deviceNumber: UInt64
    let size: UInt64
    let modified: Date

    static func capture(_ url: URL) -> Self? {
        guard url.isFileURL, !url.path.isEmpty, noSidecars(url) else { return nil }
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              a[.type] as? FileAttributeType == .typeRegular,
              let file = a[.systemFileNumber] as? NSNumber,
              let device = a[.systemNumber] as? NSNumber,
              let size = a[.size] as? NSNumber,
              let modified = a[.modificationDate] as? Date,
              size.uint64Value > 0 else { return nil }
        return Self(fileNumber: file.uint64Value, deviceNumber: device.uint64Value,
                    size: size.uint64Value, modified: modified)
    }

    private static func noSidecars(_ url: URL) -> Bool {
        for suffix in ["-wal", "-shm", "-journal"] {
            do {
                _ = try FileManager.default.attributesOfItem(atPath: url.path + suffix)
                return false
            } catch {
                let e = error as NSError
                guard e.domain == NSCocoaErrorDomain,
                      e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError else { return false }
            }
        }
        return true
    }

    func sha256(at url: URL) throws -> String? {
        guard Self.capture(url) == self else { return nil }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var bytesRead: UInt64 = 0
        while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            let (total, overflow) = bytesRead.addingReportingOverflow(UInt64(bytes.count))
            guard !overflow, total <= size else { return nil }
            bytesRead = total
            hash.update(data: bytes)
        }
        guard bytesRead == size, Self.capture(url) == self else { return nil }
        return FavoriteEntryFingerprint.hexDigest(hash.finalize())
    }
}
