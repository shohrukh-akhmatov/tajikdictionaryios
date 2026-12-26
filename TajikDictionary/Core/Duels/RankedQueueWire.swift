import Foundation

/// A local search receipt's UUID is an idempotency operation ID, never the
/// server's independently issued ticket generation.
enum RankedQueueWire {
    enum Action: String { case enqueue, status, cancel, preview, ready, decline }
    enum State: String { case queued, cancelled, declined, reservation, bothReady = "both_ready" }
    static let maximumReplyBytes = 4096
    private static let maximumSafe: Int64 = 9_007_199_254_740_991

    struct Reservation: Equatable {
        let ticketGeneration: String
        let reservationID: String
        let expiresAtMs: Int64
        let state: State
        let yourReady: Bool
        let opponentReady: Bool
        let opponentAlias: String
        /// Server reservation admission only; not a live match/start receipt.
        let startAuthorized: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            DuelEventWire.same(lhs.ticketGeneration, rhs.ticketGeneration) &&
                DuelEventWire.same(lhs.reservationID, rhs.reservationID) &&
                lhs.expiresAtMs == rhs.expiresAtMs && lhs.state == rhs.state &&
                lhs.yourReady == rhs.yourReady && lhs.opponentReady == rhs.opponentReady &&
                DuelEventWire.same(lhs.opponentAlias, rhs.opponentAlias) &&
                lhs.startAuthorized == rhs.startAuthorized
        }
    }

    enum Reply: Equatable {
        case ticket(State, generation: String, expiresAtMs: Int64)
        case reservation(Reservation)
        case error // The error text is never offered as a result or displayed.
    }

    static func validInstallID(_ value: String) -> Bool {
        PrivateCallWire.validID(value) && value != "." && value != ".." &&
            !(value.hasPrefix("__") && value.hasSuffix("__"))
    }

    static func validKey(_ key: RankedQueueKey) -> Bool {
        // New public casual entries use the fixed per-player bank.
        key.language == "en" && key.timerPolicy == DuelChessClockPolicy.current.rawValue &&
            ["classic", "escalating", "three_lives"].contains(key.matchFormat) &&
            key.topicFilter.isEmpty && !key.championship
    }

    static func enqueue(_ key: RankedQueueKey, installID: String) -> Data? {
        guard validKey(key), validInstallID(installID) else { return nil }
        let body: [String: Any] = ["action": Action.enqueue.rawValue, "installId": installID,
            "opId": key.generation.uuidString.lowercased(), "language": key.language,
            "timerPolicy": key.timerPolicy, "matchFormat": key.matchFormat,
            "championship": key.championship]
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    static func command(_ action: Action, installID: String, generation: String,
                        reservationID: String? = nil) -> Data? {
        guard action != .enqueue, validInstallID(installID),
              DuelEventWire.canonicalGeneration(generation) else { return nil }
        var body = ["action": action.rawValue, "installId": installID, "ticketGeneration": generation]
        switch action {
        case .enqueue: return nil
        case .status, .cancel: guard reservationID == nil else { return nil }
        case .preview, .ready, .decline:
            guard let reservationID, DuelEventWire.canonicalGeneration(reservationID) else { return nil }
            body["reservationId"] = reservationID
        }
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private enum Atom {
        case string(String), flag(Bool), number(Int64)
        var string: String? { if case .string(let value) = self { return value }; return nil }
        var flag: Bool? { if case .flag(let value) = self { return value }; return nil }
        var number: Int64? { if case .number(let value) = self { return value }; return nil }
    }

    /// Exact bounded flat JSON: reject duplicate keys, unknown shapes, arrays,
    /// nested payloads, coerced booleans and noncanonical unsigned integers.
    /// Decode JSON strings separately so Unicode aliases remain valid.
    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        mutating func space() {
            while index < bytes.count, [UInt8(9), 10, 13, 32].contains(bytes[index]) { index += 1 }
        }
        mutating func take(_ byte: UInt8) -> Bool {
            space()
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
        mutating func word(_ value: String) -> Bool {
            let raw = Array(value.utf8)
            guard bytes.count - index >= raw.count,
                  bytes[index..<(index + raw.count)].elementsEqual(raw) else { return false }
            index += raw.count
            return true
        }
        mutating func string() -> String? {
            space()
            let start = index
            guard take(34) else { return nil }
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if byte == 34 {
                    return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
                }
                if byte == 92 {
                    guard index < bytes.count else { return nil }
                    index += 1 // JSONDecoder validates the escape itself.
                } else if byte < 32 { return nil }
            }
            return nil
        }
        mutating func atom() -> Atom? {
            space()
            guard index < bytes.count else { return nil }
            if bytes[index] == 34 { return string().map(Atom.string) }
            if word("true") { return .flag(true) }
            if word("false") { return .flag(false) }
            let start = index
            while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            guard index > start, index - start <= 16,
                  (index - start == 1 || bytes[start] != 48),
                  let value = Int64(String(decoding: bytes[start..<index], as: UTF8.self)),
                  value <= RankedQueueWire.maximumSafe else { return nil }
            return .number(value)
        }
        mutating func fields() -> [String: Atom]? {
            guard take(123) else { return nil }
            var result: [String: Atom] = [:]
            while true {
                guard let key = string(), result[key] == nil, take(58), let value = atom() else { return nil }
                result[key] = value
                if take(125) { break }
                guard take(44) else { return nil }
            }
            space()
            return index == bytes.count ? result : nil
        }
    }

    private static func validAlias(_ value: String) -> Bool {
        // Server sanitizeAlias limits JavaScript UTF-16 length to 16 and
        // permits only Unicode letters/numbers, ASCII space, hyphen, underscore.
        guard (2...16).contains(value.utf16.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            if scalar == " " || scalar == "-" || scalar == "_" { return true }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                 .decimalNumber, .letterNumber, .otherNumber: return true
            default: return false
            }
        }
    }

    static func decode(_ data: Data) -> Reply? {
        guard (1...maximumReplyBytes).contains(data.count) else { return nil }
        var reader = Reader(bytes: Array(data))
        guard let fields = reader.fields(), let status = fields["status"]?.string else { return nil }
        if status == "error" {
            guard Set(fields.keys) == ["status", "error"],
                  let error = fields["error"]?.string, !error.isEmpty,
                  error.utf8.count <= 128 else { return nil }
            return .error
        }
        guard let state = State(rawValue: status), let generation = fields["ticketGeneration"]?.string,
              DuelEventWire.canonicalGeneration(generation), let expires = fields["expiresAtMs"]?.number,
              expires > 0 else { return nil }
        switch state {
        case .queued, .cancelled, .declined:
            guard Set(fields.keys) == ["status", "ticketGeneration", "expiresAtMs"] else { return nil }
            return .ticket(state, generation: generation, expiresAtMs: expires)
        case .reservation, .bothReady:
            guard Set(fields.keys) == ["status", "ticketGeneration", "reservationId", "expiresAtMs",
                  "yourReady", "opponentReady", "opponentAlias", "startAuthorized"],
                  let reservationID = fields["reservationId"]?.string,
                  DuelEventWire.canonicalGeneration(reservationID), !DuelEventWire.same(reservationID, generation),
                  let yourReady = fields["yourReady"]?.flag, let opponentReady = fields["opponentReady"]?.flag,
                  let startAuthorized = fields["startAuthorized"]?.flag,
                  let alias = fields["opponentAlias"]?.string, validAlias(alias),
                  (state == .bothReady) == (yourReady && opponentReady),
                  !startAuthorized || state == .bothReady else { return nil }
            return .reservation(.init(ticketGeneration: generation, reservationID: reservationID,
                expiresAtMs: expires, state: state, yourReady: yourReady, opponentReady: opponentReady,
                opponentAlias: alias, startAuthorized: startAuthorized))
        }
    }
}

/// Mandatory future transport witness. The provider (not a UI or request body)
/// vouches for the exact authenticated UID, registered install, owner epoch and
/// local owner/session. The adapter never creates an account or an App Check token.
struct RankedQueueTrustedBinding: Equatable {
    let providerID: UUID
    let owner: WordGameLaunchOrigin
    let uid: String
    let installID: String
    let ownerEpoch: String

    var structurallyValid: Bool {
        owner.owner.kind == .adult &&
            FirebaseCallableAdmission.validUID(uid) && RankedQueueWire.validInstallID(installID) &&
            RankedQueueWire.validInstallID(ownerEpoch)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.providerID == rhs.providerID && lhs.owner == rhs.owner &&
            DuelEventWire.same(lhs.owner.owner.profileID, rhs.owner.owner.profileID) &&
            DuelEventWire.same(lhs.uid, rhs.uid) && DuelEventWire.same(lhs.installID, rhs.installID) &&
            DuelEventWire.same(lhs.ownerEpoch, rhs.ownerEpoch)
    }
}

/// Unwrapped callable result bytes. A future production port must bind the
/// authenticated provider and execute the one-time admitDispatch check at the
/// actual network boundary. No port is installed by production in this patch.
@MainActor
protocol RankedQueueBytePort: AnyObject {
    func currentBinding() -> RankedQueueTrustedBinding?
    func invokeDuelMatchmake(body: Data, binding: RankedQueueTrustedBinding,
                            admitDispatch: @escaping @MainActor () -> Bool) async throws -> Data
}

@MainActor
final class RankedQueueWireService: RankedQueueService {
    struct Preview: Equatable {
        fileprivate let nonce: UUID
        let key: RankedQueueKey
        let reservation: RankedQueueWire.Reservation
    }

    private struct Ticket {
        let key: RankedQueueKey
        var serverGeneration: String?
        var ticketExpiry: Int64?
        var reservation: RankedQueueWire.Reservation?
    }

    private let port: RankedQueueBytePort
    private let binding: RankedQueueTrustedBinding
    private var ticket: Ticket?
    private var inFlight: UUID?
    private var previewReceipt: Preview?

    init?(port: RankedQueueBytePort) {
        guard let binding = port.currentBinding(), binding.structurallyValid else { return nil }
        self.port = port
        self.binding = binding
    }

    private func bindingCurrent() -> Bool { port.currentBinding() == binding }

    private func exchange(_ body: Data, key: RankedQueueKey,
                          admits: @escaping @MainActor () -> Bool) async -> RankedQueueWire.Reply? {
        guard bindingCurrent(), admits(), !Task.isCancelled, ticket?.key == key, inFlight == nil else { return nil }
        let operation = UUID()
        inFlight = operation
        var attempted = false
        var dispatched = false
        defer {
            attempted = true
            if inFlight == operation { inFlight = nil }
        }
        do {
            let bytes = try await port.invokeDuelMatchmake(body: body, binding: binding, admitDispatch: {
                guard !attempted else { return false }
                attempted = true
                guard self.inFlight == operation, self.bindingCurrent(), self.ticket?.key == key,
                      admits(), !Task.isCancelled else { return false }
                dispatched = true
                return true
            })
            guard dispatched, inFlight == operation, bindingCurrent(), ticket?.key == key,
                  admits(), !Task.isCancelled else { return nil }
            return RankedQueueWire.decode(bytes)
        } catch { return nil }
    }

    /// The exact current ticket may be reconciled after a lost status/cancel ACK,
    /// but an unknown enqueue ACK cannot be recovered by creating another search.
    func enqueue(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard ticket == nil, inFlight == nil, bindingCurrent(), admits(), !Task.isCancelled,
              let body = RankedQueueWire.enqueue(key, installID: binding.installID) else { return .unconfirmed }
        ticket = Ticket(key: key, serverGeneration: nil, ticketExpiry: nil, reservation: nil)
        guard let reply = await exchange(body, key: key, admits: admits) else { return .unconfirmed }
        return adopt(reply, key: key, initial: true, action: .enqueue)
    }

    func observe(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        await follow(.status, key: key, admits: admits)
    }

    func cancel(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        await follow(.cancel, key: key, admits: admits)
    }

    func recover(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        // The legacy recovery UI requires a confirmed terminal receipt. The
        // exact-ticket cancel endpoint is idempotent; no repeat enqueue.
        await follow(.cancel, key: key, admits: admits)
    }

    private func follow(_ action: RankedQueueWire.Action, key: RankedQueueKey,
                        admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard ticket?.key == key, let generation = ticket?.serverGeneration,
              let body = RankedQueueWire.command(action, installID: binding.installID, generation: generation),
              bindingCurrent(), admits(), !Task.isCancelled, inFlight == nil else { return .unconfirmed }
        previewReceipt = nil
        guard let reply = await exchange(body, key: key, admits: admits) else { return .unconfirmed }
        return adopt(reply, key: key, initial: false, action: action)
    }

    private func adopt(_ reply: RankedQueueWire.Reply, key: RankedQueueKey,
                       initial: Bool, action: RankedQueueWire.Action) -> RankedQueueReply {
        guard var entry = ticket, entry.key == key, bindingCurrent() else { return .unconfirmed }
        func generationMatches(_ generation: String) -> Bool {
            if let known = entry.serverGeneration { return DuelEventWire.same(known, generation) }
            return initial && action == .enqueue
        }
        switch reply {
        case .error: return .unconfirmed
        case .ticket(let state, let generation, let expiresAtMs):
            // Ticket expiry is immutable; reservation expiry is a separate
            // server value. No response can replace previously admitted evidence.
            guard generationMatches(generation),
                  entry.ticketExpiry.map({ $0 == expiresAtMs }) ?? true else { return .unconfirmed }
            switch state {
            case .queued:
                guard action == .enqueue || action == .status, entry.reservation == nil else { return .unconfirmed }
                entry.serverGeneration = generation
                entry.ticketExpiry = expiresAtMs
                ticket = entry
                return .waiting(key)
            case .cancelled, .declined:
                guard action == .enqueue || action == .status || action == .cancel ||
                    (action == .decline && state == .declined),
                    entry.reservation == nil || state == .declined else { return .unconfirmed }
                ticket = nil
                previewReceipt = nil
                return .cleared(key)
            default: return .unconfirmed
            }
        case .reservation(let reservation):
            guard action != .cancel, action != .decline,
                  action != .ready || reservation.yourReady,
                  generationMatches(reservation.ticketGeneration) else { return .unconfirmed }
            if let previous = entry.reservation {
                guard DuelEventWire.same(previous.reservationID, reservation.reservationID),
                      previous.expiresAtMs == reservation.expiresAtMs,
                      DuelEventWire.same(previous.opponentAlias, reservation.opponentAlias),
                      !previous.yourReady || reservation.yourReady,
                      !previous.opponentReady || reservation.opponentReady else { return .unconfirmed }
            }
            entry.serverGeneration = reservation.ticketGeneration
            entry.reservation = reservation
            ticket = entry
            // Old UI has no reservation/explicit-ready page. Never map this
            // to an active match, or auto-ready on its behalf.
            return .unconfirmed
        }
    }

    /// Separate future explicit reservation UI seam. A preview must be confirmed
    /// for this exact reservation before Ready can be sent.
    func preview(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> Preview? {
        guard ticket?.key == key, let previous = ticket?.reservation, bindingCurrent(), admits(),
              !Task.isCancelled, inFlight == nil,
              let body = RankedQueueWire.command(.preview, installID: binding.installID,
                  generation: previous.ticketGeneration, reservationID: previous.reservationID) else { return nil }
        previewReceipt = nil
        guard let reply = await exchange(body, key: key, admits: admits) else { return nil }
        _ = adopt(reply, key: key, initial: false, action: .preview)
        guard case .reservation(let reservation) = reply, ticket?.reservation == reservation else { return nil }
        let result = Preview(nonce: UUID(), key: key, reservation: reservation)
        previewReceipt = result
        return result
    }

    func ready(_ preview: Preview, admits: @escaping @MainActor () -> Bool) async -> RankedQueueWire.Reservation? {
        guard previewReceipt == preview, ticket?.key == preview.key, ticket?.reservation == preview.reservation,
              preview.reservation.state == .reservation, !preview.reservation.yourReady,
              bindingCurrent(), admits(), !Task.isCancelled, inFlight == nil,
              let body = RankedQueueWire.command(.ready, installID: binding.installID,
                  generation: preview.reservation.ticketGeneration, reservationID: preview.reservation.reservationID)
        else { return nil }
        previewReceipt = nil
        guard let reply = await exchange(body, key: preview.key, admits: admits) else { return nil }
        _ = adopt(reply, key: preview.key, initial: false, action: .ready)
        guard case .reservation(let reservation) = reply, ticket?.reservation == reservation,
              reservation.yourReady else { return nil }
        return reservation // Includes both_ready, not a start/match receipt.
    }

    func decline(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard ticket?.key == key, let previous = ticket?.reservation, bindingCurrent(), admits(),
              !Task.isCancelled, inFlight == nil,
              let body = RankedQueueWire.command(.decline, installID: binding.installID,
                  generation: previous.ticketGeneration, reservationID: previous.reservationID) else { return .unconfirmed }
        previewReceipt = nil
        guard let reply = await exchange(body, key: key, admits: admits) else { return .unconfirmed }
        return adopt(reply, key: key, initial: false, action: .decline)
    }
}
