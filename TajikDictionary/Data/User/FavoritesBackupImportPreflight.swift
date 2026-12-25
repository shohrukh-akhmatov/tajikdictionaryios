import Foundation

/// Read-only dispatch preflight for a future migration caller. Never passes an
/// ambiguous or qualified envelope to the permissive legacy backup decoder.
enum FavoritesBackupImportPreflight {
    static let maxBytes = QualifiedFavoriteOperationCodec.maxEncodedBytes
    static let maxDepth = 64
    static let maxNodes = 500_000

    /// Lower bound on the emitted ProfileBackup v1 JSON, excluding outer
    /// envelope, arrays, optional fields, string escaping and whitespace.
    /// Every row is an object (one node) with mandatory scalar values
    /// (one node each). Compact ASCII keys plus braces, colon, commas and
    /// minimum one-byte values give the byte bound; real output is larger.
    struct ProfileExportRowBudget {
        enum Row: CaseIterable {
            case favorite, flashcard, dailyLog, weeklyChallenge, grammarTopic, grammarAttempt

            var minimum: (nodes: Int, bytes: Int) {
                switch self {
                case .favorite: return (6, 59)
                case .flashcard: return (23, 359)
                case .dailyLog: return (8, 117)
                case .weeklyChallenge: return (12, 189)
                case .grammarTopic: return (17, 256)
                case .grammarAttempt: return (10, 125)
                }
            }
        }

        private(set) var remainingNodes = FavoritesBackupImportPreflight.maxNodes
        private(set) var remainingBytes = FavoritesBackupImportPreflight.maxBytes

        func maximumRows(of row: Row) -> Int {
            let minimum = row.minimum
            return min(remainingNodes / minimum.nodes, remainingBytes / minimum.bytes)
        }

        mutating func consume(_ count: Int, of row: Row) -> Bool {
            guard count >= 0, count <= maximumRows(of: row) else { return false }
            // Division check above also proves multiplication cannot overflow.
            remainingNodes -= count * row.minimum.nodes
            remainingBytes -= count * row.minimum.bytes
            return true
        }
    }

    enum LegacyVersion: Equatable {
        case absent, v1, v2
    }

    enum LegacyKind: Equatable {
        case favoritesArray
        case singleV1V2(version: LegacyVersion)
        case profilesV1(version: LegacyVersion)
    }

    enum Refusal: Equatable {
        case tooLarge, malformedOrAmbiguous, unsupportedFormat
    }

    enum Result: Equatable {
        case qualified(QualifiedFavoriteOperationEnvelope, original: Data)
        case legacyUnresolved(LegacyKind, original: Data)
        case refused(Refusal)
    }

    static func inspect(_ data: Data) -> Result {
        guard data.count <= maxBytes else { return .refused(.tooLarge) }
        var reader = BackupPreflightJSONReader(bytes: Array(data))
        guard let document = reader.document() else { return .refused(.malformedOrAmbiguous) }
        switch document {
        case .arrayValue(let rows):
            guard rows.allSatisfy({ $0.object != nil }) else { return .refused(.malformedOrAmbiguous) }
            return .legacyUnresolved(.favoritesArray, original: data)
        case .objectValue(let fields):
            return inspectObject(fields, original: data)
        default:
            return .refused(.malformedOrAmbiguous)
        }
    }

    /// Use exactly the same bounded preflight as Check Backup, but accept only
    /// the versioned profile envelope produced by this legacy export path.
    /// No import or restore authority is granted by this test.
    static func isValidatedProfileExport(_ data: Data) -> Bool {
        if case .legacyUnresolved(.profilesV1(version: .v1), _) = inspect(data) { return true }
        return false
    }

    /// Syntax-only reuse of the bounded strict reader; callers still own their
    /// typed shape and semantic admission. No backup classification changes.
    static func hasStrictJSONShape(_ data: Data, maxBytes: Int,
                                   canonicalIntegerFields: Set<String> = [],
                                   requireASCIIKeys: Bool = false) -> Bool {
        guard maxBytes > 0, maxBytes <= Self.maxBytes, !data.isEmpty, data.count <= maxBytes else { return false }
        var reader = BackupPreflightJSONReader(bytes: Array(data))
        guard let document = reader.document() else { return false }
        if canonicalIntegerFields.isEmpty && !requireASCIIKeys { return true }

        func exactInteger(_ value: BackupPreflightJSON) -> Bool {
            guard let lexeme = value.number, let parsed = Int64(lexeme) else { return false }
            return String(parsed) == lexeme
        }
        func validIntegers(_ value: BackupPreflightJSON) -> Bool {
            if let object = value.object {
                for (rawKey, child) in object.fields {
                    // Selected journal schemas have only exact ASCII field names.
                    // Reject canonical-equivalent Unicode aliases before a Swift
                    // String-keyed Foundation object can merge them.
                    if requireASCIIKeys && !rawKey.allSatisfy({ $0 < 128 }) { return false }
                    let key = String(decoding: rawKey, as: UTF8.self)
                    if canonicalIntegerFields.contains(key) {
                        if let elements = child.array {
                            guard elements.allSatisfy(exactInteger) else { return false }
                        } else if !exactInteger(child) { return false }
                    }
                    guard validIntegers(child) else { return false }
                }
            } else if let elements = value.array {
                guard elements.allSatisfy(validIntegers) else { return false }
            }
            return true
        }
        return validIntegers(document)
    }

    /// Strict raw Settings registry identity extraction using this same bounded
    /// JSON reader. No LearnerProfile decoder defaults, duplicate-key fallback,
    /// rounded numeric timestamps or changes to legacy backup classification.
    static func strictStoreRegistryIdentities(_ data: Data) -> [QualifiedStoreRegistryIdentity]? {
        guard !data.isEmpty, data.count <= 65_536 else { return nil }
        var reader = BackupPreflightJSONReader(bytes: Array(data))
        guard case .arrayValue(let rows)? = reader.document(),
              (1...LearnerProfile.maxProfiles).contains(rows.count) else { return nil }
        var result: [QualifiedStoreRegistryIdentity] = []
        for row in rows {
            guard let fields = row.object,
                  let id = fields["id"]?.string,
                  let kind = fields["kind"]?.string, ProfileKind(rawValue: kind) != nil,
                  let lexeme = fields["createdAt"]?.number,
                  let creation = Int64(lexeme), lexeme == String(creation),
                  creation >= 0, creation <= QualifiedFavoriteOperationCodec.maxInteger
            else { return nil }
            result.append(.init(id: id, role: kind, createdAtMs: creation))
        }
        return result
    }

    private static let qualifiedMarkers = ["qualifiedFavoriteVersion", "learnerIncarnation", "operations", "legacyUnresolved"]
    private static let profileMarkers = ["profiles", "activeProfileId", "app"]
    private static let singleMarkers = [
        "favorites", "flashcards", "progress", "dailyLogs", "placement", "diagnosticPlacement",
        "deletedFavoriteIds", "deletedFavoriteTombstones", "weeklyChallenges",
        "grammarTopicProgress", "grammarTestAttempts", "history", "chunkCards", "readerDocuments",
        "gradedStoryProgress", "mediaLessonProgress", "errorEvents", "coinLedger", "weeklyHabit"
    ]

    private static let rowArrayKeys = [
        "favorites", "progress", "flashcards", "dailyLogs", "weeklyChallenges",
        "grammarTopicProgress", "grammarTestAttempts"
    ]

    private static func inspectObject(_ fields: BackupPreflightObject, original: Data) -> Result {
        let format = fields["format"]
        let version = fields["version"]
        if format?.string == QualifiedFavoriteOperationCodec.format ||
            qualifiedMarkers.contains(where: { fields[$0] != nil }) {
            guard let exact = QualifiedFavoriteOperationCodec.decode(original) else {
                return .refused(.malformedOrAmbiguous)
            }
            return .qualified(exact, original: original)
        }

        if fields["profiles"] != nil {
            guard !singleMarkers.contains(where: { fields[$0] != nil }),
                  format == nil || format?.string == FavoritesBackup.profileBackupFormat,
                  version == nil || version?.number == "1",
                  let profiles = fields["profiles"]?.array,
                  profiles.allSatisfy({ row in
                      guard let object = row.object else { return false }
                      return validProfileEntry(object)
                  }),
                  optionalObject(fields["app"], nullAllowed: true),
                  fields["activeProfileId"] == nil || fields["activeProfileId"]?.string != nil ||
                    fields["activeProfileId"]?.isNull == true
            else { return .refused(.malformedOrAmbiguous) }
            return .legacyUnresolved(.profilesV1(version: version == nil ? .absent : .v1), original: original)
        }

        guard format == nil else { return .refused(.unsupportedFormat) }
        guard version == nil || version?.number == "1" || version?.number == "2" else {
            return .refused(.unsupportedFormat)
        }
        guard !profileMarkers.contains(where: { fields[$0] != nil }),
              let favorites = fields["favorites"]?.array,
              favorites.allSatisfy({ $0.object != nil }),
              optionalRows(fields["flashcards"], nullAllowed: true),
              optionalRows(fields["dailyLogs"], nullAllowed: true),
              optionalObject(fields["placement"], nullAllowed: true),
              optionalObject(fields["diagnosticPlacement"], nullAllowed: true)
        else { return .refused(.malformedOrAmbiguous) }
        let legacyVersion: LegacyVersion = version == nil ? .absent : (version?.number == "1" ? .v1 : .v2)
        return .legacyUnresolved(.singleV1V2(version: legacyVersion), original: original)
    }

    private static func validProfileEntry(_ object: BackupPreflightObject) -> Bool {
        // Shape only: absence/unknown metadata never conveys learner authority.
        // Do not read or validate IDs, numeric rows, timestamps or tombstone contents.
        optionalObject(object["profile"], nullAllowed: false) &&
        optionalObject(object["settings"], nullAllowed: false) &&
        rowArrayKeys.allSatisfy({ optionalRows(object[$0], nullAllowed: false) }) &&
        optionalArray(object["deletedFavoriteIds"], nullAllowed: false) &&
        optionalObject(object["deletedFavoriteTombstones"], nullAllowed: false)
    }

    private static func optionalRows(_ value: BackupPreflightJSON?, nullAllowed: Bool) -> Bool {
        value == nil || (nullAllowed && value?.isNull == true) ||
            (value?.array?.allSatisfy({ $0.object != nil }) == true)
    }

    private static func optionalArray(_ value: BackupPreflightJSON?, nullAllowed: Bool) -> Bool {
        value == nil || (nullAllowed && value?.isNull == true) || value?.array != nil
    }

    private static func optionalObject(_ value: BackupPreflightJSON?, nullAllowed: Bool) -> Bool {
        value == nil || (nullAllowed && value?.isNull == true) || value?.object != nil
    }
}

// Exact decoded UTF-8 key bytes, not Swift String's canonical-equivalence
// equality. Escaped / unescaped spellings of the same key still collide.
private struct BackupPreflightObject {
    let fields: [Data: BackupPreflightJSON]

    subscript(_ key: String) -> BackupPreflightJSON? { fields[Data(key.utf8)] }
}

private indirect enum BackupPreflightJSON {
    case objectValue(BackupPreflightObject)
    case arrayValue([BackupPreflightJSON])
    case stringValue(String)
    case numberValue(String)
    case boolean
    case null

    var object: BackupPreflightObject? {
        if case .objectValue(let value) = self { return value }
        return nil
    }
    var array: [BackupPreflightJSON]? {
        if case .arrayValue(let value) = self { return value }
        return nil
    }
    var string: String? {
        if case .stringValue(let value) = self { return value }
        return nil
    }
    var number: String? {
        if case .numberValue(let value) = self { return value }
        return nil
    }
    var isNull: Bool {
        if case .null = self { return true }
        return false
    }
}

/// Bounded complete JSON syntax reader for heterogeneous legacy backup values.
/// Strict UTF-8 and decoded-key duplicate checks at every depth; no Foundation
/// dictionary load, number coercion, re-encoding or restoration.
private struct BackupPreflightJSONReader {
    let bytes: [UInt8]
    private var index = 0
    private var remainingNodes = FavoritesBackupImportPreflight.maxNodes

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func document() -> BackupPreflightJSON? {
        guard let value = read(depth: 0) else { return nil }
        whitespace()
        return index == bytes.count ? value : nil
    }

    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func whitespace() {
        while let byte = next, byte == 9 || byte == 10 || byte == 13 || byte == 32 {
            index += 1
        }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard next == byte else { return false }
        index += 1
        return true
    }

    private mutating func literal(_ bytes: [UInt8]) -> Bool {
        for byte in bytes {
            guard take(byte) else { return false }
        }
        return true
    }

    private mutating func read(depth: Int) -> BackupPreflightJSON? {
        guard depth <= FavoritesBackupImportPreflight.maxDepth, remainingNodes > 0 else { return nil }
        remainingNodes -= 1
        whitespace()
        guard let byte = next else { return nil }
        switch byte {
        case 123:
            guard depth < FavoritesBackupImportPreflight.maxDepth else { return nil }
            index += 1
            whitespace()
            var fields: [Data: BackupPreflightJSON] = [:]
            if take(125) { return .objectValue(.init(fields: fields)) }
            while true {
                whitespace()
                guard let keyText = readString() else { return nil }
                let key = Data(keyText.utf8)
                guard fields[key] == nil else { return nil }
                whitespace()
                guard take(58), let value = read(depth: depth + 1) else { return nil }
                fields[key] = value
                whitespace()
                if take(125) { return .objectValue(.init(fields: fields)) }
                guard take(44) else { return nil }
            }
        case 91:
            guard depth < FavoritesBackupImportPreflight.maxDepth else { return nil }
            index += 1
            whitespace()
            var rows: [BackupPreflightJSON] = []
            if take(93) { return .arrayValue(rows) }
            while true {
                guard let value = read(depth: depth + 1) else { return nil }
                rows.append(value)
                whitespace()
                if take(93) { return .arrayValue(rows) }
                guard take(44) else { return nil }
            }
        case 34: return readString().map(BackupPreflightJSON.stringValue)
        case 45, 48...57: return readNumber().map(BackupPreflightJSON.numberValue)
        case 116: return literal([116, 114, 117, 101]) ? .boolean : nil
        case 102: return literal([102, 97, 108, 115, 101]) ? .boolean : nil
        case 110: return literal([110, 117, 108, 108]) ? .null : nil
        default: return nil
        }
    }

    private mutating func digits() -> Bool {
        let start = index
        while let byte = next, (48...57).contains(byte) { index += 1 }
        return index > start
    }

    private mutating func readNumber() -> String? {
        let start = index
        _ = take(45)
        if take(48) {
            if let byte = next, (48...57).contains(byte) { return nil }
        } else {
            guard let byte = next, (49...57).contains(byte), digits() else { return nil }
        }
        if take(46), !digits() { return nil }
        if take(101) || take(69) {
            if !take(43) { _ = take(45) }
            guard digits() else { return nil }
        }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func hexQuad() -> UInt32? {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let byte = next else { return nil }
            index += 1
            let digit: UInt8
            switch byte {
            case 48...57: digit = byte - 48
            case 65...70: digit = byte - 55
            case 97...102: digit = byte - 87
            default: return nil
            }
            value = value * 16 + UInt32(digit)
        }
        return value
    }

    private mutating func readString() -> String? {
        guard take(34) else { return nil }
        var decoded: [UInt8] = []
        while let byte = next {
            index += 1
            if byte == 34 { return String(bytes: decoded, encoding: .utf8) }
            if byte == 92 {
                guard let escape = next else { return nil }
                index += 1
                switch escape {
                case 34, 47, 92: decoded.append(escape)
                case 98: decoded.append(8)
                case 102: decoded.append(12)
                case 110: decoded.append(10)
                case 114: decoded.append(13)
                case 116: decoded.append(9)
                case 117:
                    guard var scalar = hexQuad() else { return nil }
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard take(92), take(117), let low = hexQuad(),
                              (0xDC00...0xDFFF).contains(low) else { return nil }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + low - 0xDC00
                    }
                    guard let unicode = UnicodeScalar(scalar) else { return nil }
                    decoded.append(contentsOf: String(unicode).utf8)
                default: return nil
                }
            } else {
                guard byte >= 32 else { return nil }
                decoded.append(byte)
            }
        }
        return nil
    }
}
