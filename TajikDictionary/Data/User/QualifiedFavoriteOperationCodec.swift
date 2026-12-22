import Foundation

/// Unmounted wire prerequisite. This distinct envelope is never passed to legacy
/// FavoritesBackup import or a live store. It is not cross-revision identity.
struct QualifiedFavoriteOperationIdentity: Hashable {
    let packageSha256: String
    let entryId: Int64
    let rowFingerprint: String
}

struct QualifiedFavoriteOperationSnapshot: Equatable {
    let lang: String
    let headword: String
    let preview: String
    let previewTarget: String
    let addedAtMs: Int64

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lang == rhs.lang && lhs.previewTarget == rhs.previewTarget &&
            lhs.addedAtMs == rhs.addedAtMs &&
            lhs.headword.utf8.elementsEqual(rhs.headword.utf8) &&
            lhs.preview.utf8.elementsEqual(rhs.preview.utf8)
    }
}

enum QualifiedFavoriteOperationKind: String {
    case save, delete
}

struct QualifiedFavoriteOperation: Equatable {
    let operationId: String
    let parentOperationId: String?
    let kind: QualifiedFavoriteOperationKind
    let identity: QualifiedFavoriteOperationIdentity
    let snapshot: QualifiedFavoriteOperationSnapshot
    let occurredAtMs: Int64
}

struct QualifiedFavoriteOperationEnvelope: Equatable {
    let learnerIncarnation: String
    let operations: [QualifiedFavoriteOperation]
    let legacyUnresolved: [String]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.learnerIncarnation == rhs.learnerIncarnation &&
            lhs.operations == rhs.operations &&
            lhs.legacyUnresolved.count == rhs.legacyUnresolved.count &&
            zip(lhs.legacyUnresolved, rhs.legacyUnresolved).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }
}

/// A small bounded JSON reader for this contract, not Foundation's permissive
/// duplicate-key dictionary conversion. Keys are decoded before uniqueness checks.
private enum QualifiedFavoriteJSON {
    case object([String: QualifiedFavoriteJSON])
    case array([QualifiedFavoriteJSON])
    case string(String)
    case number(String)
    case null
}

private struct QualifiedFavoriteJSONReader {
    let bytes: [UInt8]
    private(set) var index = 0
    private var remainingNodes = 100_000

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func document() -> QualifiedFavoriteJSON? {
        guard let value = read(depth: 0) else { return nil }
        whitespace()
        return index == bytes.count ? value : nil
    }

    private mutating func whitespace() {
        while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }

    private mutating func read(depth: Int) -> QualifiedFavoriteJSON? {
        // The largest valid v3 envelope has fewer than 63,000 value nodes.
        // Refuse oversized malformed nested arrays before allocating their AST.
        guard depth <= 8, remainingNodes > 0 else { return nil }
        remainingNodes -= 1
        whitespace()
        guard index < bytes.count else { return nil }
        switch bytes[index] {
        case 123: // {
            index += 1
            whitespace()
            var result: [String: QualifiedFavoriteJSON] = [:]
            if take(125) { return .object(result) }
            while true {
                whitespace()
                guard result.count < 32, let key = string(), result[key] == nil else { return nil }
                whitespace()
                guard take(58), let value = read(depth: depth + 1) else { return nil }
                result[key] = value
                whitespace()
                if take(125) { return .object(result) }
                guard take(44) else { return nil }
            }
        case 91: // [
            index += 1
            whitespace()
            var result: [QualifiedFavoriteJSON] = []
            if take(93) { return .array(result) }
            while true {
                guard result.count < QualifiedFavoriteOperationCodec.maxOperations,
                      let value = read(depth: depth + 1) else { return nil }
                result.append(value)
                whitespace()
                if take(93) { return .array(result) }
                guard take(44) else { return nil }
            }
        case 34:
            return string().map(QualifiedFavoriteJSON.string)
        case 110:
            guard take(110), take(117), take(108), take(108) else { return nil }
            return .null
        case 48...57:
            // Only literal nonnegative integers are used in outer version tags.
            let start = index
            while index < bytes.count, (48...57).contains(bytes[index]) {
                index += 1
                guard index - start <= 16 else { return nil }
            }
            let raw = String(decoding: bytes[start..<index], as: UTF8.self)
            guard raw.count == 1 || raw.first != "0" else { return nil }
            return .number(raw)
        default:
            return nil
        }
    }

    private mutating func hexQuad() -> UInt32? {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard index < bytes.count else { return nil }
            let ch = bytes[index]
            index += 1
            let digit: UInt8
            switch ch {
            case 48...57: digit = ch - 48
            case 65...70: digit = ch - 55
            case 97...102: digit = ch - 87
            default: return nil
            }
            value = value * 16 + UInt32(digit)
        }
        return value
    }

    private mutating func string() -> String? {
        guard take(34) else { return nil }
        var decoded: [UInt8] = []
        while index < bytes.count {
            let ch = bytes[index]
            index += 1
            if ch == 34 { return String(bytes: decoded, encoding: .utf8) }
            if ch == 92 {
                guard index < bytes.count else { return nil }
                let escape = bytes[index]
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
                guard ch >= 32 else { return nil }
                decoded.append(ch)
            }
            guard decoded.count <= QualifiedFavoriteOperationCodec.maxTextBytes else { return nil }
        }
        return nil
    }
}

enum QualifiedFavoriteOperationCodec {
    static let format = "jahon-qualified-favorite-operations"
    static let maxEncodedBytes = 5_000_000
    static let maxOperations = 4_096
    static let maxLegacy = 1_024
    static let maxTextBytes = 65_536
    static let maxInteger: Int64 = 9_007_199_254_740_991
    private static let languages = Set(["tg", "ru", "en", "uz"])

    private static func dictionary(_ json: QualifiedFavoriteJSON, keys: Set<String>) -> [String: QualifiedFavoriteJSON]? {
        guard case .object(let fields) = json, Set(fields.keys) == keys else { return nil }
        return fields
    }

    private static func string(_ value: QualifiedFavoriteJSON?) -> String? {
        guard let value, case .string(let text) = value else { return nil }
        return text
    }

    private static func number(_ value: QualifiedFavoriteJSON?) -> String? {
        guard let value, case .number(let text) = value else { return nil }
        return text
    }

    private static func array(_ value: QualifiedFavoriteJSON?) -> [QualifiedFavoriteJSON]? {
        guard let value, case .array(let items) = value else { return nil }
        return items
    }

    private static func integer(_ text: String?, positive: Bool) -> Int64? {
        guard let text, !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              text.utf8.count == 1 || text.utf8.first != 48,
              let value = Int64(text), value <= maxInteger,
              value >= (positive ? 1 : 0) else { return nil }
        return value
    }

    static func canonicalUUID(_ value: String) -> Bool {
        value.utf8.count == 36 && UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    private static func hash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func raw(_ value: String) -> Bool {
        value.utf8.count <= maxTextBytes && !value.utf8.contains(0)
    }

    // Explicit shared Unicode White_Space codepoints; never normalize or trim
    // any valid nonblank snapshot text. Opaque legacy strings are unchanged.
    private static func isWhitespace(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
             0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        default:
            return false
        }
    }

    private static func nonblank(_ value: String) -> Bool {
        raw(value) && value.unicodeScalars.contains { !isWhitespace($0) }
    }

    static func validIdentity(_ identity: QualifiedFavoriteOperationIdentity) -> Bool {
        identity.entryId > 0 && identity.entryId <= maxInteger &&
            hash(identity.packageSha256) && hash(identity.rowFingerprint)
    }

    private static func valid(_ snapshot: QualifiedFavoriteOperationSnapshot) -> Bool {
        languages.contains(snapshot.lang) && languages.contains(snapshot.previewTarget) &&
            snapshot.lang != snapshot.previewTarget && nonblank(snapshot.headword) && nonblank(snapshot.preview) &&
            snapshot.addedAtMs >= 0 && snapshot.addedAtMs <= maxInteger
    }

    private static func operation(_ json: QualifiedFavoriteJSON) -> QualifiedFavoriteOperation? {
        guard let fields = dictionary(json, keys: ["operationId", "parentOperationId", "kind", "identity", "snapshot", "occurredAtMs"]),
              let id = string(fields["operationId"]), let rawKind = string(fields["kind"]),
              let kind = QualifiedFavoriteOperationKind(rawValue: rawKind),
              let identityJSON = fields["identity"],
              let identityFields = dictionary(identityJSON, keys: ["packageSha256", "entryId", "rowFingerprint"]),
              let package = string(identityFields["packageSha256"]),
              let entryId = integer(string(identityFields["entryId"]), positive: true),
              let fingerprint = string(identityFields["rowFingerprint"]),
              let snapshotJSON = fields["snapshot"],
              let snapshotFields = dictionary(snapshotJSON, keys: ["lang", "headword", "preview", "previewTarget", "addedAtMs"]),
              let lang = string(snapshotFields["lang"]), let headword = string(snapshotFields["headword"]),
              let preview = string(snapshotFields["preview"]), let previewTarget = string(snapshotFields["previewTarget"]),
              let added = integer(string(snapshotFields["addedAtMs"]), positive: false),
              let occurred = integer(string(fields["occurredAtMs"]), positive: false) else { return nil }
        let parent: String?
        if case .some(.null) = fields["parentOperationId"] { parent = nil }
        else if let value = string(fields["parentOperationId"]) { parent = value }
        else { return nil }
        return .init(operationId: id, parentOperationId: parent, kind: kind,
                     identity: .init(packageSha256: package, entryId: entryId, rowFingerprint: fingerprint),
                     snapshot: .init(lang: lang, headword: headword, preview: preview, previewTarget: previewTarget, addedAtMs: added),
                     occurredAtMs: occurred)
    }

    static func decode(_ data: Data) -> QualifiedFavoriteOperationEnvelope? {
        guard data.count <= maxEncodedBytes else { return nil }
        var reader = QualifiedFavoriteJSONReader(bytes: Array(data))
        guard let json = reader.document(),
              let fields = dictionary(json, keys: ["format", "version", "qualifiedFavoriteVersion", "learnerIncarnation", "operations", "legacyUnresolved"]),
              string(fields["format"]) == format, number(fields["version"]) == "3",
              number(fields["qualifiedFavoriteVersion"]) == "2",
              let learner = string(fields["learnerIncarnation"]),
              let operations = array(fields["operations"]), operations.count <= maxOperations,
              let legacy = array(fields["legacyUnresolved"]), legacy.count <= maxLegacy else { return nil }
        let decodedOperations = operations.compactMap(operation)
        let decodedLegacy = legacy.compactMap { string($0) }
        guard decodedOperations.count == operations.count, decodedLegacy.count == legacy.count else { return nil }
        let envelope = QualifiedFavoriteOperationEnvelope(learnerIncarnation: learner, operations: decodedOperations,
                                                          legacyUnresolved: decodedLegacy)
        return validate(envelope) ? envelope : nil
    }
    /// Validate known edges now; a missing parent is not invented or dropped.
    /// Callers may preserve incomplete remote histories, but cannot apply them.
    static func validate(_ envelope: QualifiedFavoriteOperationEnvelope) -> Bool {
        guard canonicalUUID(envelope.learnerIncarnation), envelope.operations.count <= maxOperations,
              envelope.legacyUnresolved.count <= maxLegacy,
              envelope.legacyUnresolved.allSatisfy({ !$0.isEmpty && raw($0) }) else { return false }
        var byID: [String: QualifiedFavoriteOperation] = [:]
        for operation in envelope.operations {
            guard canonicalUUID(operation.operationId),
                  operation.parentOperationId.map(canonicalUUID) ?? true,
                  operation.parentOperationId != operation.operationId,
                  operation.parentOperationId != nil || operation.kind == .save,
                  validIdentity(operation.identity), valid(operation.snapshot),
                  operation.occurredAtMs >= 0 && operation.occurredAtMs <= maxInteger,
                  byID[operation.operationId] == nil else { return false }
            byID[operation.operationId] = operation
        }
        for operation in envelope.operations {
            if let parentID = operation.parentOperationId, let parent = byID[parentID] {
                guard operation.identity == parent.identity, operation.kind != parent.kind,
                      operation.kind != .delete || operation.snapshot == parent.snapshot else { return false }
            }
        }
        // Iterative traversal bounds stack usage for a long or hostile chain.
        var finished = Set<String>()
        for operation in envelope.operations {
            var path = Set<String>()
            var next: String? = operation.operationId
            while let id = next, !finished.contains(id), let row = byID[id] {
                guard path.insert(id).inserted else { return false }
                next = row.parentOperationId
            }
            finished.formUnion(path)
        }
        return true
    }

    private static func quote(_ text: String) -> String {
        var quoted = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 34: quoted += "\\\""
            case 92: quoted += "\\\\"
            case 0...31: quoted += String(format: "\\u%04x", scalar.value)
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        quoted += "\""
        return quoted
    }

    private static func encodeOperation(_ operation: QualifiedFavoriteOperation) -> String {
        let identity = operation.identity
        let snapshot = operation.snapshot
        let parent = operation.parentOperationId.map(quote) ?? "null"
        let encodedIdentity = [
            "{\"packageSha256\":", quote(identity.packageSha256),
            ",\"entryId\":", quote(String(identity.entryId)),
            ",\"rowFingerprint\":", quote(identity.rowFingerprint), "}"
        ].joined()
        let encodedSnapshot = [
            "{\"lang\":", quote(snapshot.lang), ",\"headword\":", quote(snapshot.headword),
            ",\"preview\":", quote(snapshot.preview), ",\"previewTarget\":", quote(snapshot.previewTarget),
            ",\"addedAtMs\":", quote(String(snapshot.addedAtMs)), "}"
        ].joined()
        return [
            "{\"operationId\":", quote(operation.operationId), ",\"parentOperationId\":", parent,
            ",\"kind\":", quote(operation.kind.rawValue), ",\"identity\":", encodedIdentity,
            ",\"snapshot\":", encodedSnapshot, ",\"occurredAtMs\":", quote(String(operation.occurredAtMs)), "}"
        ].joined()
    }

    static func encode(_ envelope: QualifiedFavoriteOperationEnvelope) -> Data? {
        guard validate(envelope) else { return nil }
        // Avoid unbounded string construction for locally constructed envelopes.
        var output = Data()
        func append(_ text: String) -> Bool {
            guard text.utf8.count <= maxEncodedBytes - output.count else { return false }
            output.append(contentsOf: text.utf8)
            return true
        }
        guard append("{\"format\":" + quote(format) + ",\"version\":3,\"qualifiedFavoriteVersion\":2,\"learnerIncarnation\":" +
                     quote(envelope.learnerIncarnation) + ",\"operations\":[") else { return nil }
        for (index, operation) in envelope.operations.enumerated() {
            guard (index == 0 || append(",")), append(encodeOperation(operation)) else { return nil }
        }
        guard append("],\"legacyUnresolved\":[") else { return nil }
        for (index, legacy) in envelope.legacyUnresolved.enumerated() {
            guard (index == 0 || append(",")), append(quote(legacy)) else { return nil }
        }
        guard append("]}") else { return nil }
        return output
    }
}

enum QualifiedFavoriteLocalEvidence: Equatable {
    case provenEmpty
    case unresolved
    case knownTip(operationId: String, liveSnapshot: QualifiedFavoriteOperationSnapshot?)
}

enum QualifiedFavoriteMergeReason: String {
    case invalid = "INVALID"
    case wrongLearner = "WRONG_LEARNER"
    case legacyUnresolved = "LEGACY_UNRESOLVED"
    case differentIdentity = "DIFFERENT_IDENTITY"
    case collidingOperation = "COLLIDING_OPERATION"
    case missingParent = "MISSING_PARENT"
    case divergent = "DIVERGENT"
    case localEvidence = "LOCAL_EVIDENCE"
}

enum QualifiedFavoriteMergeResult: Equatable {
    case noChange
    /// Full verified target chain, root first. This is a proposal, never a
    /// writer or a deletion permission. A future writer derives the suffix.
    case proposeDescendant([QualifiedFavoriteOperation])
    case unresolved(QualifiedFavoriteMergeReason)
}

enum QualifiedFavoriteMergePlanner {
    private enum Chain {
        case complete([QualifiedFavoriteOperation])
        case incomplete(QualifiedFavoriteMergeReason)
    }

    private static func chain(_ rows: [QualifiedFavoriteOperation]) -> Chain {
        guard !rows.isEmpty else { return .complete([]) }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.operationId, $0) })
        if rows.contains(where: { row in
            row.parentOperationId.map { byID[$0] == nil } ?? false
        }) { return .incomplete(.missingParent) }
        let roots = rows.filter { $0.parentOperationId == nil }
        guard roots.count == 1, let root = roots.first else { return .incomplete(.divergent) }
        var children: [String: QualifiedFavoriteOperation] = [:]
        for row in rows {
            if let parent = row.parentOperationId {
                guard children[parent] == nil else { return .incomplete(.divergent) }
                children[parent] = row
            }
        }
        var ordered = [root]
        while let next = children[ordered[ordered.count - 1].operationId] {
            guard ordered.count < rows.count else { return .incomplete(.divergent) }
            ordered.append(next)
        }
        return ordered.count == rows.count ? .complete(ordered) : .incomplete(.divergent)
    }

    private static func matchesLocalEvidence(_ evidence: QualifiedFavoriteLocalEvidence,
                                             chain: [QualifiedFavoriteOperation]) -> Bool {
        switch evidence {
        case .provenEmpty:
            return chain.isEmpty
        case .unresolved:
            return false
        case .knownTip(let operationId, let liveSnapshot):
            guard let last = chain.last, last.operationId == operationId else { return false }
            if last.kind == .save { return liveSnapshot == last.snapshot }
            return liveSnapshot == nil
        }
    }

    /// Inputs stay unchanged. Other targets' histories and raw legacy records are
    /// not dropped even on NO_CHANGE. Neither the current package nor the local
    /// slot evidence is manufactured here; a future atomic owner-bound writer is
    /// a separate gate. Wall-clock timestamps never choose an operation winner.
    static func plan(local: QualifiedFavoriteOperationEnvelope,
                     incoming: QualifiedFavoriteOperationEnvelope,
                     expectedLearner: String,
                     currentIdentity: QualifiedFavoriteOperationIdentity,
                     evidence: QualifiedFavoriteLocalEvidence) -> QualifiedFavoriteMergeResult {
        guard QualifiedFavoriteOperationCodec.encode(local) != nil,
              QualifiedFavoriteOperationCodec.encode(incoming) != nil,
              QualifiedFavoriteOperationCodec.canonicalUUID(expectedLearner),
              QualifiedFavoriteOperationCodec.validIdentity(currentIdentity) else { return .unresolved(.invalid) }
        let target = currentIdentity
        guard local.learnerIncarnation == expectedLearner, incoming.learnerIncarnation == expectedLearner else {
            return .unresolved(.wrongLearner)
        }
        guard local.legacyUnresolved.isEmpty, incoming.legacyUnresolved.isEmpty else {
            return .unresolved(.legacyUnresolved)
        }
        guard !(local.operations + incoming.operations).contains(where: {
            $0.identity.entryId == target.entryId && $0.identity != target
        }) else { return .unresolved(.differentIdentity) }

        var union = local.operations
        var byID = Dictionary(uniqueKeysWithValues: union.map { ($0.operationId, $0) })
        for row in incoming.operations {
            if let existing = byID[row.operationId] {
                guard existing == row else { return .unresolved(.collidingOperation) }
            } else {
                union.append(row)
                byID[row.operationId] = row
            }
        }
        let merged = QualifiedFavoriteOperationEnvelope(learnerIncarnation: expectedLearner,
                                                        operations: union, legacyUnresolved: [])
        guard QualifiedFavoriteOperationCodec.encode(merged) != nil else { return .unresolved(.invalid) }
        if case .unresolved = evidence { return .unresolved(.localEvidence) }
        let localChain: [QualifiedFavoriteOperation]
        switch chain(local.operations.filter { $0.identity == target }) {
        case .complete(let ordered): localChain = ordered
        case .incomplete(let reason): return .unresolved(reason)
        }
        guard matchesLocalEvidence(evidence, chain: localChain) else { return .unresolved(.localEvidence) }

        let mergedChain: [QualifiedFavoriteOperation]
        switch chain(union.filter { $0.identity == target }) {
        case .complete(let ordered): mergedChain = ordered
        case .incomplete(let reason): return .unresolved(reason)
        }
        guard mergedChain.count >= localChain.count,
              Array(mergedChain.prefix(localChain.count)) == localChain else { return .unresolved(.divergent) }
        if mergedChain.count == localChain.count { return .noChange }
        return .proposeDescendant(mergedChain)
    }
}
