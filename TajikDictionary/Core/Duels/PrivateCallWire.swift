import Foundation

/// Private creator wire only. No provider, auth/account fallback, preview,
/// recipient acceptance, join/start or legacy DuelLaunchConfig is defined here.
enum PrivateCallWireOperation: String {
    case create, lookupCreateReceipt, creatorStatus, cancel
    case lookupCancel = "lookupCancelReceipt"
}

struct PrivateCallCreateRequest: Equatable {
    let requestId: String
    let lexiconVersion: String

    init?(requestId: String, lexiconVersion: String) {
        guard PrivateCallWire.validID(requestId), PrivateCallWire.validID(lexiconVersion) else { return nil }
        self.requestId = requestId
        self.lexiconVersion = lexiconVersion
    }
}

struct PrivateCallCancelRequest: Equatable {
    let callId: String
    let requestId: String

    init?(callId: String, requestId: String) {
        guard PrivateCallWire.validID(callId), PrivateCallWire.validID(requestId) else { return nil }
        self.callId = callId
        self.requestId = requestId
    }
}

/// Only an actual creator reply can construct this memory-only receipt.
/// No Codable/raw token accessor/description reveals the bearer.
struct PrivateCallWaiting: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let callId: String
    let expiresAtMs: Int64
    private let token: String

    fileprivate init?(callId: String, token: String, expiresAtMs: Int64) {
        guard PrivateCallWire.validID(callId),
              StrictAppLinks.canonicalPrivateCallURL(capability: token, isChild: false) != nil,
              PrivateCallWire.validUInt(expiresAtMs) else { return nil }
        self.callId = callId
        self.token = token
        self.expiresAtMs = expiresAtMs
    }

    /// The mounted creator UI calls only from a fresh explicit Share action,
    /// after a matching current waiting status. This is not a public raw getter.
    func shareURL(isChild: Bool) -> URL? {
        StrictAppLinks.canonicalPrivateCallURL(capability: token, isChild: isChild)
    }

    var description: String { "<private waiting receipt>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["redacted": true]) }
}

struct PrivateCallReservation: Equatable {
    let matchId: String
    let generation: Int64
    let readyDeadlineMs: Int64
}

enum PrivateCallCreateReply: Equatable {
    case waiting(PrivateCallWaiting)
    case unavailable
    case unknown
}

enum PrivateCallCreatorStatus: Equatable {
    case waiting(callId: String, expiresAtMs: Int64)
    case reserved(PrivateCallReservation)
    case closed
    case unknown
}

enum PrivateCallCancelReply: Equatable {
    case cancelled
    case unavailable
    case unknown
}

/// Strict flat JSON schema for the actual creator wire. Every field is ASCII
/// ID/status/token or an unsigned safe integer; no escapes, nesting, duplicate
/// keys, trailing data, negative zero, booleans, lossy number conversions or
/// unknown fields. Backend's exact emitted fixture is the acceptance baseline.
enum PrivateCallWire {
    static let maxSafe: Int64 = 9_007_199_254_740_991
    private static let maxReplyBytes = 4_096

    static func validID(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                $0 == 46 || $0 == 95 || $0 == 58 || $0 == 45
        }
    }
    static func validUInt(_ value: Int64) -> Bool { (0...maxSafe).contains(value) }

    static func createBytes(_ request: PrivateCallCreateRequest) -> Data {
        Data("{\"requestId\":\"\(request.requestId)\",\"lexiconVersion\":\"\(request.lexiconVersion)\"}".utf8)
    }

    static func statusBytes(callId: String) -> Data? {
        guard validID(callId) else { return nil }
        return Data("{\"callId\":\"\(callId)\"}".utf8)
    }

    static func cancelBytes(_ request: PrivateCallCancelRequest) -> Data {
        Data("{\"callId\":\"\(request.callId)\",\"requestId\":\"\(request.requestId)\"}".utf8)
    }

    private enum Atom: Equatable {
        case string(String)
        case integer(Int64)
        var string: String? { if case .string(let v) = self { return v }; return nil }
        var integer: Int64? { if case .integer(let v) = self { return v }; return nil }
    }

    private struct FlatReader {
        let bytes: [UInt8]
        var index = 0

        mutating func whitespace() {
            while index < bytes.count, [UInt8(9), 10, 13, 32].contains(bytes[index]) { index += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            whitespace()
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }

        mutating func quoted() -> String? {
            guard take(34) else { return nil }
            let start = index
            while index < bytes.count, bytes[index] != 34 {
                let b = bytes[index]
                guard (32...126).contains(b), b != 92 else { return nil }
                index += 1
            }
            guard index < bytes.count else { return nil }
            let value = String(decoding: bytes[start..<index], as: UTF8.self)
            index += 1
            return value
        }

        mutating func unsigned() -> Int64? {
            whitespace()
            let start = index
            while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            let count = index - start
            guard (1...16).contains(count), count == 1 || bytes[start] != 48,
                  let parsed = Int64(String(decoding: bytes[start..<index], as: UTF8.self)),
                  PrivateCallWire.validUInt(parsed) else { return nil }
            return parsed
        }

        mutating func fields() -> [String: Atom]? {
            guard take(123) else { return nil }
            var result: [String: Atom] = [:]
            // Every valid response has at least its status.
            while true {
                guard let key = quoted(), !key.isEmpty, result[key] == nil, take(58) else { return nil }
                whitespace()
                if index < bytes.count, bytes[index] == 34 {
                    guard let value = quoted() else { return nil }
                    result[key] = .string(value)
                } else {
                    guard let value = unsigned() else { return nil }
                    result[key] = .integer(value)
                }
                if take(125) { break }
                guard take(44) else { return nil }
            }
            whitespace()
            return index == bytes.count ? result : nil
        }
    }

    private static func fields(_ data: Data) -> [String: Atom]? {
        guard (1...maxReplyBytes).contains(data.count) else { return nil }
        var reader = FlatReader(bytes: Array(data))
        return reader.fields()
    }

    static func decodeCreate(_ data: Data, lookup: Bool) -> PrivateCallCreateReply? {
        guard let f = fields(data), let status = f["status"]?.string else { return nil }
        if status == "waiting" {
            guard Set(f.keys) == ["status", "callId", "token", "expiresAtMs"],
                  let id = f["callId"]?.string, let token = f["token"]?.string,
                  let expires = f["expiresAtMs"]?.integer,
                  let receipt = PrivateCallWaiting(callId: id, token: token, expiresAtMs: expires)
            else { return nil }
            return .waiting(receipt)
        }
        guard f.count == 1 else { return nil }
        if lookup && status == "unknown" { return .unknown }
        if !lookup && status == "unavailable" { return .unavailable }
        return nil
    }

    static func decodeStatus(_ data: Data) -> PrivateCallCreatorStatus? {
        guard let f = fields(data), let status = f["status"]?.string else { return nil }
        switch status {
        case "waiting":
            guard Set(f.keys) == ["status", "callId", "expiresAtMs"],
                  let id = f["callId"]?.string, validID(id), let expires = f["expiresAtMs"]?.integer else { return nil }
            return .waiting(callId: id, expiresAtMs: expires)
        case "reserved":
            guard Set(f.keys) == ["status", "matchId", "generation", "readyDeadlineMs"],
                  let id = f["matchId"]?.string, validID(id),
                  let generation = f["generation"]?.integer, let deadline = f["readyDeadlineMs"]?.integer
            else { return nil }
            return .reserved(.init(matchId: id, generation: generation, readyDeadlineMs: deadline))
        case "closed": return f.count == 1 ? .closed : nil
        case "unknown": return f.count == 1 ? .unknown : nil
        default: return nil
        }
    }

    static func decodeCancel(_ data: Data, lookup: Bool) -> PrivateCallCancelReply? {
        guard let f = fields(data), f.count == 1, let status = f["status"]?.string else { return nil }
        if status == "cancelled" { return .cancelled }
        if lookup && status == "unknown" { return .unknown }
        if !lookup && status == "unavailable" { return .unavailable }
        return nil
    }
}

/// Future authenticated trusted provider can implement this byte port. No
/// implementation is installed by production, and no identity is in the body.
@MainActor
protocol PrivateCallBytePort: AnyObject {
    func invoke(_ operation: PrivateCallWireOperation, body: Data,
                admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data
}

enum PrivateCallWireError: Error { case unconfirmed }

/// Actual strict byte-to-typed creator adapter; an invalid response is UNKNOWN,
/// never a fabricated unavailable, waiting, cancelled or reservation result.
@MainActor
final class PrivateCallWireService {
    private let port: PrivateCallBytePort

    init(port: PrivateCallBytePort) { self.port = port }

    private func reply(_ operation: PrivateCallWireOperation, _ body: Data,
                       current: @escaping @MainActor () -> Bool) async throws -> Data {
        var attempted = false
        var admitted = false
        defer { attempted = true }
        guard current(), !Task.isCancelled else { throw PrivateCallWireError.unconfirmed }
        do {
            let bytes = try await port.invoke(operation, body: body, admitDispatch: {
                guard !attempted else { return false }
                attempted = true
                guard current(), !Task.isCancelled else { return false }
                admitted = true
                return true
            })
            guard admitted, current(), !Task.isCancelled else { throw PrivateCallWireError.unconfirmed }
            return bytes
        }
        catch is CancellationError { throw CancellationError() }
        catch { throw PrivateCallWireError.unconfirmed } // Never export provider error text.
    }

    func create(_ request: PrivateCallCreateRequest, lookup: Bool, current: @escaping @MainActor () -> Bool) async throws -> PrivateCallCreateReply {
        let bytes = try await reply(lookup ? .lookupCreateReceipt : .create, PrivateCallWire.createBytes(request), current: current)
        guard let result = PrivateCallWire.decodeCreate(bytes, lookup: lookup) else { throw PrivateCallWireError.unconfirmed }
        return result
    }

    func creatorStatus(callId: String, current: @escaping @MainActor () -> Bool) async throws -> PrivateCallCreatorStatus {
        guard let body = PrivateCallWire.statusBytes(callId: callId) else { throw PrivateCallWireError.unconfirmed }
        let bytes = try await reply(.creatorStatus, body, current: current)
        guard let result = PrivateCallWire.decodeStatus(bytes) else { throw PrivateCallWireError.unconfirmed }
        return result
    }

    func cancel(_ request: PrivateCallCancelRequest, lookup: Bool, current: @escaping @MainActor () -> Bool) async throws -> PrivateCallCancelReply {
        let bytes = try await reply(lookup ? .lookupCancel : .cancel, PrivateCallWire.cancelBytes(request), current: current)
        guard let result = PrivateCallWire.decodeCancel(bytes, lookup: lookup) else { throw PrivateCallWireError.unconfirmed }
        return result
    }
}
