import Foundation

/// No provider or auth/account fallback. An acceptance receipt is never a start.
enum PrivateCallWireOperation: String {
    case reservationStatus, join, lookupJoinReceipt, decline, lookupDeclineReceipt, startForParticipant, lookupParticipantStartReceipt
    case create, lookupCreateReceipt, creatorStatus, cancel, accept, lookupAcceptReceipt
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

enum InvitationReply: Equatable {
    case reserved(PrivateCallReservation)
    case taken, unavailable, unknown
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
/// keys, trailing data, negative zero, coerced booleans, lossy number conversions or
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
        case flag(Bool)
        var flag: Bool? { if case .flag(let value) = self { return value }; return nil }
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
                if bytes[index...].starts(with: "true".utf8) {
                    index += 4
                    result[key] = .flag(true)
                } else if bytes[index...].starts(with: "false".utf8) {
                    index += 5
                    result[key] = .flag(false)
                } else if index < bytes.count, bytes[index] == 34 {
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

    enum ParticipantReply: Equatable {
        case status(ready: Bool, otherReady: Bool, observed: Int64, countdown: Int64?, expires: Int64?)
        // Historical receipt only. No current-turn or active clock authority.
        case started(firstSlot: String, letter: String, started: Int64, deadline: Int64)
        case closed, ready, unknown, unavailable
    }

    static func participantBody(_ r: PrivateCallReservation, requestId: String?) -> Data? {
        guard validID(r.matchId), validUInt(r.generation), requestId.map(validID) ?? true else { return nil }
        let suffix = requestId.map { ",\"requestId\":\"\($0)\"" } ?? ""
        return Data("{\"matchId\":\"\(r.matchId)\",\"generation\":\(r.generation)\(suffix)}".utf8)
    }

    static func participantReply(_ op: PrivateCallWireOperation, _ data: Data, _ r: PrivateCallReservation,
                                 slot: String, lexicon: String) -> ParticipantReply? {
        guard let f = fields(data), let status = f["status"]?.string, ["creator", "acceptor"].contains(slot),
              validID(lexicon) else { return nil }
        if f.count == 1 {
            switch op {
            case .reservationStatus:
                if status == "closed" { return .closed }
                return status == "unknown" ? .unknown : nil
            case .lookupJoinReceipt, .lookupDeclineReceipt, .lookupParticipantStartReceipt:
                if op == .lookupDeclineReceipt && status == "declined" { return .closed }
                return status == "unknown" ? .unknown : nil
            case .join, .decline, .startForParticipant:
                if op == .decline && status == "declined" { return .closed }
                return status == "unavailable" ? .unavailable : nil
            default: return nil
            }
        }
        guard f["matchId"]?.string == r.matchId, f["generation"]?.integer == r.generation else { return nil }
        if op == .join || op == .lookupJoinReceipt {
            return status == "ready" && f.count == 3 ? .ready : nil
        }
        guard f["participantSlot"]?.string == slot else { return nil }
        if op == .reservationStatus {
            guard let ready = f["selfReady"]?.flag, let other = f["otherReady"]?.flag,
                  let observed = f["observedAtMs"]?.integer, f["readyDeadlineMs"]?.integer == r.readyDeadlineMs
            else { return nil }
            if status == "reserved", f.count == 8, !(ready && other), observed < r.readyDeadlineMs {
                return .status(ready: ready, otherReady: other, observed: observed, countdown: nil, expires: nil)
            }
            guard status == "countdown", f.count == 10, ready, other,
                  let countdown = f["countdownDeadlineMs"]?.integer, let expiry = f["reservationExpiresAtMs"]?.integer,
                  (1...30_000).contains(expiry - countdown), countdown - observed <= 10_000, observed < expiry
            else { return nil }
            return .status(ready: true, otherReady: true, observed: observed, countdown: countdown, expires: expiry)
        }
        guard op == .startForParticipant || op == .lookupParticipantStartReceipt,
              status == "started", f.count == 13, let first = f["firstSlot"]?.string,
              ["creator", "acceptor"].contains(first), let letter = f["firstLetter"]?.string,
              letter.utf8.count == 1, let byte = letter.utf8.first, (65...90).contains(byte),
              let started = f["startedAtMs"]?.integer, let deadline = f["deadlineMs"]?.integer,
              let turnDurationMs = f["turnDurationMs"]?.integer,
              PrivateMatchWire.allowedTurnDurationsMs.contains(turnDurationMs),
              deadline - started == turnDurationMs, f["language"]?.string == "en",
              f["format"]?.string == "classic", f["timing"]?.string == "fixed-live",
              f["lexiconVersion"]?.string == lexicon else { return nil }
        return .started(firstSlot: first, letter: letter, started: started, deadline: deadline)
    }

    static func decodeAcceptance(_ data: Data, lookup: Bool) -> InvitationReply? {
        if case .reserved(let reservation)? = decodeStatus(data) { return .reserved(reservation) }
        guard let f = fields(data), f.count == 1, let status = f["status"]?.string else { return nil }
        if lookup { return status == "unknown" ? .unknown : nil }
        if status == "taken" { return .taken }
        return status == "unavailable" ? .unavailable : nil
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

    func participant(_ op: PrivateCallWireOperation, _ reservation: PrivateCallReservation, requestId: String?,
                     slot: String, lexicon: String, current: @escaping @MainActor () -> Bool) async throws -> PrivateCallWire.ParticipantReply {
        let needsID = [PrivateCallWireOperation.join, .lookupJoinReceipt, .decline, .lookupDeclineReceipt].contains(op)
        guard needsID == (requestId != nil),
              needsID || [PrivateCallWireOperation.reservationStatus, .startForParticipant, .lookupParticipantStartReceipt].contains(op),
              let body = PrivateCallWire.participantBody(reservation, requestId: requestId)
        else { throw PrivateCallWireError.unconfirmed }
        let data = try await reply(op, body, current: current)
        guard let value = PrivateCallWire.participantReply(op, data, reservation, slot: slot, lexicon: lexicon)
        else { throw PrivateCallWireError.unconfirmed }
        return value
    }

    func accept(_ token: PrivateCallCapability, request: PrivateCallCreateRequest, lookup: Bool,
                current: @escaping @MainActor () -> Bool) async throws -> InvitationReply {
        let data = try await reply(lookup ? .lookupAcceptReceipt : .accept,
                                   token.acceptanceBody(request), current: current)
        guard let value = PrivateCallWire.decodeAcceptance(data, lookup: lookup)
        else { throw PrivateCallWireError.unconfirmed }
        return value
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
