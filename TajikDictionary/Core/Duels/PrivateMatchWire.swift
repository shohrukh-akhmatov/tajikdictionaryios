import Foundation

/// Participant-gated private match wire operations matching
/// `private-challenge-gameplay-wire-fixture.json`.
enum PrivateMatchWireOperation: String {
    case currentMatch
    case submitMove
    case lookupMoveReceipt
    case settleTimeout
    case lookupTimeoutReceipt
}

enum PrivateMatchRejectReason: String, Equatable, Sendable {
    case operationConflict = "operation_conflict"
    case notCurrentTurn = "not_current_turn"
    case turnClosed = "turn_closed"
    case lexiconVersion = "lexicon_version"
    case wordNotPublished = "word_not_published"
    case wordNotEligible = "word_not_eligible"
    case notTimedOut = "not_timed_out"

    static let moveReasons: Set<PrivateMatchRejectReason> = [
        .operationConflict, .notCurrentTurn, .turnClosed,
        .lexiconVersion, .wordNotPublished, .wordNotEligible
    ]
    static let timeoutReasons: Set<PrivateMatchRejectReason> = [.notTimedOut]
}

struct PrivateMatchCursorRequest: Equatable, Sendable {
    let matchId: String
    let generation: Int64
    let afterTurn: Int64

    init?(matchId: String, generation: Int64, afterTurn: Int64) {
        guard PrivateCallWire.validID(matchId),
              PrivateCallWire.validUInt(generation),
              PrivateCallWire.validUInt(afterTurn) else { return nil }
        self.matchId = matchId
        self.generation = generation
        self.afterTurn = afterTurn
    }
}

struct PrivateMatchMoveRequest: Equatable, Sendable {
    let matchId: String
    let generation: Int64
    let expectedTurn: Int64
    let opId: String
    let wordId: String
    let lexiconVersion: String

    init?(matchId: String, generation: Int64, expectedTurn: Int64,
          opId: String, wordId: String, lexiconVersion: String) {
        guard PrivateCallWire.validID(matchId),
              PrivateCallWire.validUInt(generation),
              PrivateCallWire.validUInt(expectedTurn),
              PrivateCallWire.validID(opId),
              PrivateCallWire.validID(wordId),
              PrivateCallWire.validID(lexiconVersion) else { return nil }
        self.matchId = matchId
        self.generation = generation
        self.expectedTurn = expectedTurn
        self.opId = opId
        self.wordId = wordId
        self.lexiconVersion = lexiconVersion
    }
}

struct PrivateMatchTimeoutRequest: Equatable, Sendable {
    let matchId: String
    let generation: Int64
    let expectedTurn: Int64

    init?(matchId: String, generation: Int64, expectedTurn: Int64) {
        guard PrivateCallWire.validID(matchId),
              PrivateCallWire.validUInt(generation),
              PrivateCallWire.validUInt(expectedTurn) else { return nil }
        self.matchId = matchId
        self.generation = generation
        self.expectedTurn = expectedTurn
    }
}

struct PrivateMatchEvent: Equatable, Sendable {
    let expectedTurn: Int64
    let wordId: String
    let moverSlot: String
    let nextLetter: String
}

struct PrivateMatchSettlement: Equatable, Sendable {
    let matchId: String
    let generation: Int64
    let expectedTurn: Int64
    let winnerSlot: String
    let timedOutSlot: String
    let reason: String
}

struct PrivateMatchSnapshot: Equatable, Sendable {
    let isSettled: Bool
    let matchId: String
    let generation: Int64
    let participantSlot: String
    let currentSlot: String
    let turn: Int64
    let requiredLetter: String
    let deadlineMs: Int64
    let observedAtMs: Int64
    let lexiconVersion: String
    let fromTurn: Int64
    let nextCursor: Int64
    let events: [PrivateMatchEvent]
    let settlement: PrivateMatchSettlement?
}

enum PrivateMatchSnapshotReply: Equatable, Sendable {
    case snapshot(PrivateMatchSnapshot)
    case unknown
}

struct PrivateMatchMoveAccepted: Equatable, Sendable {
    let matchId: String
    let generation: Int64
    let expectedTurn: Int64
    let opId: String
    let wordId: String
    let lexiconVersion: String
    let nextTurn: Int64
    let nextSlot: String
    let nextLetter: String
}

enum PrivateMatchMoveReply: Equatable, Sendable {
    case accepted(PrivateMatchMoveAccepted)
    case rejected(PrivateMatchRejectReason)
    case unavailable
    case unknown
}

enum PrivateMatchTimeoutReply: Equatable, Sendable {
    case settled(PrivateMatchSettlement)
    case rejected(PrivateMatchRejectReason)
    case unavailable
    case unknown
}

/// Strict ASCII JSON wire codec for private match gameplay.
/// No escapes, duplicates, trailing data, floats, negative zero, coerced booleans,
/// unknown fields, or unbounded arrays. Max page bytes: 16384; max events/page: 32.
enum PrivateMatchWire {
    static let maxSafe: Int64 = PrivateCallWire.maxSafe
    static let maxReplyBytes = 16_384
    static let maxEventsPerPage = 32
    static let allowedTurnDurationsMs: Set<Int64> = [30_000, 45_000, 60_000]
    static let turnDurationMs: Int64 = 30_000
    static let timeoutGraceMs: Int64 = 750

    static func validSlot(_ value: String) -> Bool {
        value == "creator" || value == "acceptor"
    }

    static func otherSlot(_ value: String) -> String? {
        switch value {
        case "creator": return "acceptor"
        case "acceptor": return "creator"
        default: return nil
        }
    }

    static func validUpperLetter(_ value: String) -> Bool {
        value.utf8.count == 1 && (65...90).contains(value.utf8.first!)
    }

    static func currentMatchBytes(_ request: PrivateMatchCursorRequest) -> Data {
        Data("{\"matchId\":\"\(request.matchId)\",\"generation\":\(request.generation),\"afterTurn\":\(request.afterTurn)}".utf8)
    }

    static func moveBytes(_ request: PrivateMatchMoveRequest) -> Data {
        Data("{\"matchId\":\"\(request.matchId)\",\"generation\":\(request.generation),\"expectedTurn\":\(request.expectedTurn),\"opId\":\"\(request.opId)\",\"wordId\":\"\(request.wordId)\",\"lexiconVersion\":\"\(request.lexiconVersion)\"}".utf8)
    }

    static func timeoutBytes(_ request: PrivateMatchTimeoutRequest) -> Data {
        Data("{\"matchId\":\"\(request.matchId)\",\"generation\":\(request.generation),\"expectedTurn\":\(request.expectedTurn)}".utf8)
    }

    // MARK: - Strict ASCII JSON Reader

    private enum JSONValue {
        case string(String)
        case integer(Int64)
        case events([PrivateMatchEvent])

        var string: String? { if case .string(let v) = self { return v }; return nil }
        var integer: Int64? { if case .integer(let v) = self { return v }; return nil }
        var events: [PrivateMatchEvent]? { if case .events(let v) = self { return v }; return nil }
    }

    private struct StrictReader {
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

        mutating func readEvent() -> PrivateMatchEvent? {
            guard take(123) else { return nil }
            var map: [String: JSONValue] = [:]
            while true {
                guard let key = quoted(), !key.isEmpty, map[key] == nil, take(58) else { return nil }
                whitespace()
                guard index < bytes.count else { return nil }
                if bytes[index] == 34 {
                    guard let value = quoted() else { return nil }
                    map[key] = .string(value)
                } else {
                    guard let value = unsigned() else { return nil }
                    map[key] = .integer(value)
                }
                if take(125) { break }
                guard take(44) else { return nil }
            }
            guard Set(map.keys) == ["expectedTurn", "wordId", "moverSlot", "nextLetter"],
                  let expectedTurn = map["expectedTurn"]?.integer,
                  let wordId = map["wordId"]?.string, PrivateCallWire.validID(wordId),
                  let moverSlot = map["moverSlot"]?.string, PrivateMatchWire.validSlot(moverSlot),
                  let nextLetter = map["nextLetter"]?.string, PrivateMatchWire.validUpperLetter(nextLetter)
            else { return nil }
            return .init(expectedTurn: expectedTurn, wordId: wordId, moverSlot: moverSlot, nextLetter: nextLetter)
        }

        mutating func readEventsArray() -> [PrivateMatchEvent]? {
            guard take(91) else { return nil }
            var result: [PrivateMatchEvent] = []
            if take(93) { return result }
            while true {
                guard result.count < PrivateMatchWire.maxEventsPerPage,
                      let event = readEvent() else { return nil }
                result.append(event)
                if take(93) { break }
                guard take(44) else { return nil }
            }
            return result
        }

        mutating func readRoot(allowEvents: Bool) -> [String: JSONValue]? {
            guard take(123) else { return nil }
            var result: [String: JSONValue] = [:]
            while true {
                guard let key = quoted(), !key.isEmpty, result[key] == nil, take(58) else { return nil }
                whitespace()
                guard index < bytes.count else { return nil }
                if allowEvents && key == "events" {
                    guard let list = readEventsArray() else { return nil }
                    result[key] = .events(list)
                } else if bytes[index] == 34 {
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

    private static func parse(_ data: Data, allowEvents: Bool) -> [String: JSONValue]? {
        guard (1...maxReplyBytes).contains(data.count) else { return nil }
        var reader = StrictReader(bytes: Array(data))
        return reader.readRoot(allowEvents: allowEvents)
    }

    // MARK: - Typed Decoders

    private static let activeSnapshotKeys: Set<String> = [
        "status", "matchId", "generation", "participantSlot", "currentSlot",
        "turn", "requiredLetter", "deadlineMs", "observedAtMs", "lexiconVersion",
        "language", "format", "timing", "turnDurationMs", "fromTurn", "nextCursor", "events"
    ]
    private static let settledSnapshotKeys: Set<String> = activeSnapshotKeys.union([
        "winnerSlot", "timedOutSlot", "reason"
    ])
    private static let moveAcceptedKeys: Set<String> = [
        "status", "matchId", "generation", "expectedTurn", "opId",
        "wordId", "lexiconVersion", "nextTurn", "nextSlot", "nextLetter"
    ]
    private static let timeoutSettledKeys: Set<String> = [
        "status", "reason", "matchId", "generation", "expectedTurn",
        "winnerSlot", "timedOutSlot"
    ]

    static func decodeCurrentMatch(_ data: Data,
                                   request: PrivateMatchCursorRequest,
                                   slot: String,
                                   lexiconVersion: String) -> PrivateMatchSnapshotReply? {
        guard validSlot(slot), PrivateCallWire.validID(lexiconVersion),
              let f = parse(data, allowEvents: true),
              let status = f["status"]?.string else { return nil }
        if f.count == 1 {
            return status == "unknown" ? .unknown : nil
        }
        guard status == "active" || status == "settled" else { return nil }
        let isSettled = (status == "settled")
        let expectedKeys = isSettled ? settledSnapshotKeys : activeSnapshotKeys
        guard Set(f.keys) == expectedKeys,
              f["matchId"]?.string == request.matchId,
              f["generation"]?.integer == request.generation,
              f["participantSlot"]?.string == slot,
              let currentSlot = f["currentSlot"]?.string, validSlot(currentSlot),
              let turn = f["turn"]?.integer,
              let requiredLetter = f["requiredLetter"]?.string, validUpperLetter(requiredLetter),
              let deadlineMs = f["deadlineMs"]?.integer,
              let observedAtMs = f["observedAtMs"]?.integer,
              f["lexiconVersion"]?.string == lexiconVersion,
              f["language"]?.string == "en",
              f["format"]?.string == "classic",
              f["timing"]?.string == "fixed-live",
              let turnDurationMs = f["turnDurationMs"]?.integer,
              allowedTurnDurationsMs.contains(turnDurationMs),
              let fromTurn = f["fromTurn"]?.integer, fromTurn == request.afterTurn,
              let nextCursor = f["nextCursor"]?.integer,
              let events = f["events"]?.events
        else { return nil }

        // Server deadline bound: never allow impossible future deadline > observedAtMs + turnDurationMs.
        guard deadlineMs - observedAtMs <= turnDurationMs else { return nil }

        // Contiguous cursor and page bounds.
        guard events.count <= maxEventsPerPage,
              nextCursor >= fromTurn,
              nextCursor <= turn,
              fromTurn <= maxSafe - Int64(events.count),
              nextCursor == fromTurn + Int64(events.count)
        else { return nil }

        for (offset, event) in events.enumerated() {
            guard event.expectedTurn == fromTurn + Int64(offset) else { return nil }
            if offset > 0 && event.moverSlot == events[offset - 1].moverSlot {
                return nil
            }
        }
        if let last = events.last, nextCursor == turn {
            guard last.moverSlot != currentSlot, last.nextLetter == requiredLetter else { return nil }
        }

        var settlement: PrivateMatchSettlement?
        if isSettled {
            guard let winnerSlot = f["winnerSlot"]?.string, validSlot(winnerSlot),
                  let timedOutSlot = f["timedOutSlot"]?.string, validSlot(timedOutSlot),
                  winnerSlot != timedOutSlot,
                  timedOutSlot == currentSlot,
                  let reason = f["reason"]?.string, reason == "timeout",
                  deadlineMs <= maxSafe - timeoutGraceMs,
                  observedAtMs >= deadlineMs + timeoutGraceMs
            else { return nil }
            settlement = .init(matchId: request.matchId, generation: request.generation,
                               expectedTurn: turn, winnerSlot: winnerSlot,
                               timedOutSlot: timedOutSlot, reason: reason)
        }

        return .snapshot(.init(
            isSettled: isSettled,
            matchId: request.matchId,
            generation: request.generation,
            participantSlot: slot,
            currentSlot: currentSlot,
            turn: turn,
            requiredLetter: requiredLetter,
            deadlineMs: deadlineMs,
            observedAtMs: observedAtMs,
            lexiconVersion: lexiconVersion,
            fromTurn: fromTurn,
            nextCursor: nextCursor,
            events: events,
            settlement: settlement
        ))
    }

    static func decodeMove(_ data: Data,
                           request: PrivateMatchMoveRequest,
                           slot: String,
                           lookup: Bool) -> PrivateMatchMoveReply? {
        guard validSlot(slot), let expectedNextSlot = otherSlot(slot),
              let f = parse(data, allowEvents: false),
              let status = f["status"]?.string else { return nil }
        if f.count == 1 {
            if lookup && status == "unknown" { return .unknown }
            if !lookup && status == "unavailable" { return .unavailable }
            return nil
        }
        if status == "rejected" {
            guard !lookup, f.count == 2,
                  let rawReason = f["reason"]?.string,
                  let reason = PrivateMatchRejectReason(rawValue: rawReason),
                  PrivateMatchRejectReason.moveReasons.contains(reason)
            else { return nil }
            return .rejected(reason)
        }
        guard status == "accepted",
              Set(f.keys) == moveAcceptedKeys,
              f["matchId"]?.string == request.matchId,
              f["generation"]?.integer == request.generation,
              f["expectedTurn"]?.integer == request.expectedTurn,
              f["opId"]?.string == request.opId,
              f["wordId"]?.string == request.wordId,
              f["lexiconVersion"]?.string == request.lexiconVersion,
              request.expectedTurn < maxSafe,
              let nextTurn = f["nextTurn"]?.integer, nextTurn == request.expectedTurn + 1,
              let nextSlot = f["nextSlot"]?.string, nextSlot == expectedNextSlot,
              let nextLetter = f["nextLetter"]?.string, validUpperLetter(nextLetter)
        else { return nil }
        return .accepted(.init(
            matchId: request.matchId,
            generation: request.generation,
            expectedTurn: request.expectedTurn,
            opId: request.opId,
            wordId: request.wordId,
            lexiconVersion: request.lexiconVersion,
            nextTurn: nextTurn,
            nextSlot: nextSlot,
            nextLetter: nextLetter
        ))
    }

    static func decodeTimeout(_ data: Data,
                              request: PrivateMatchTimeoutRequest,
                              lookup: Bool) -> PrivateMatchTimeoutReply? {
        guard let f = parse(data, allowEvents: false),
              let status = f["status"]?.string else { return nil }
        if f.count == 1 {
            if lookup && status == "unknown" { return .unknown }
            if !lookup && status == "unavailable" { return .unavailable }
            return nil
        }
        if status == "rejected" {
            guard !lookup, f.count == 2,
                  let rawReason = f["reason"]?.string,
                  let reason = PrivateMatchRejectReason(rawValue: rawReason),
                  PrivateMatchRejectReason.timeoutReasons.contains(reason)
            else { return nil }
            return .rejected(reason)
        }
        guard status == "settled",
              Set(f.keys) == timeoutSettledKeys,
              let reason = f["reason"]?.string, reason == "timeout",
              f["matchId"]?.string == request.matchId,
              f["generation"]?.integer == request.generation,
              f["expectedTurn"]?.integer == request.expectedTurn,
              let winnerSlot = f["winnerSlot"]?.string, validSlot(winnerSlot),
              let timedOutSlot = f["timedOutSlot"]?.string, validSlot(timedOutSlot),
              winnerSlot != timedOutSlot
        else { return nil }
        return .settled(.init(
            matchId: request.matchId,
            generation: request.generation,
            expectedTurn: request.expectedTurn,
            winnerSlot: winnerSlot,
            timedOutSlot: timedOutSlot,
            reason: reason
        ))
    }
}

// MARK: - Byte Port & Service

@MainActor
protocol PrivateMatchBytePort: AnyObject {
    func invoke(_ operation: PrivateMatchWireOperation, body: Data,
                admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data
}

enum PrivateMatchWireError: Error { case unconfirmed }

@MainActor
final class PrivateMatchWireService {
    private let port: PrivateMatchBytePort

    init(port: PrivateMatchBytePort) { self.port = port }

    private func reply(_ operation: PrivateMatchWireOperation, _ body: Data,
                       current: @escaping @MainActor () -> Bool) async throws -> Data {
        var attempted = false
        var admitted = false
        defer { attempted = true }
        guard current(), !Task.isCancelled else { throw PrivateMatchWireError.unconfirmed }
        do {
            let bytes = try await port.invoke(operation, body: body, admitDispatch: {
                guard !attempted else { return false }
                attempted = true
                guard current(), !Task.isCancelled else { return false }
                admitted = true
                return true
            })
            guard admitted, current(), !Task.isCancelled else { throw PrivateMatchWireError.unconfirmed }
            return bytes
        }
        catch is CancellationError { throw CancellationError() }
        catch { throw PrivateMatchWireError.unconfirmed }
    }

    func currentMatch(_ request: PrivateMatchCursorRequest,
                      slot: String,
                      lexiconVersion: String,
                      current: @escaping @MainActor () -> Bool) async throws -> PrivateMatchSnapshotReply {
        let bytes = try await reply(.currentMatch, PrivateMatchWire.currentMatchBytes(request), current: current)
        guard let decoded = PrivateMatchWire.decodeCurrentMatch(bytes, request: request, slot: slot, lexiconVersion: lexiconVersion)
        else { throw PrivateMatchWireError.unconfirmed }
        return decoded
    }

    func submitMove(_ request: PrivateMatchMoveRequest,
                    slot: String,
                    lookup: Bool,
                    current: @escaping @MainActor () -> Bool) async throws -> PrivateMatchMoveReply {
        let op: PrivateMatchWireOperation = lookup ? .lookupMoveReceipt : .submitMove
        let bytes = try await reply(op, PrivateMatchWire.moveBytes(request), current: current)
        guard let decoded = PrivateMatchWire.decodeMove(bytes, request: request, slot: slot, lookup: lookup)
        else { throw PrivateMatchWireError.unconfirmed }
        return decoded
    }

    func settleTimeout(_ request: PrivateMatchTimeoutRequest,
                       lookup: Bool,
                       current: @escaping @MainActor () -> Bool) async throws -> PrivateMatchTimeoutReply {
        let op: PrivateMatchWireOperation = lookup ? .lookupTimeoutReceipt : .settleTimeout
        let bytes = try await reply(op, PrivateMatchWire.timeoutBytes(request), current: current)
        guard let decoded = PrivateMatchWire.decodeTimeout(bytes, request: request, lookup: lookup)
        else { throw PrivateMatchWireError.unconfirmed }
        return decoded
    }
}
