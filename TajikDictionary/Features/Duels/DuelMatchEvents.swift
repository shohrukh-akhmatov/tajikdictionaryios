import Foundation
import SwiftUI

/// A verified transport must bind this exact, explicitly admitted launch.
/// It must not establish identity from an installation ID alone or mint a
/// fresh owner when the screen consumes an older launch. No default provider.
struct DuelMatchEventRequest: Equatable {
    let launchID: UUID
    let visitID: UUID
    let foregroundGeneration: UUID
    let owner: WordGameMountedOwner
    let installID: String
    let matchID: String
    let language: String
    let matchFormat: String
    let timerPolicy: String
    let topicFilter: String
    let resumeAfterCursor: Int64?

    static func == (a: Self, b: Self) -> Bool {
        a.launchID == b.launchID && a.visitID == b.visitID &&
            a.foregroundGeneration == b.foregroundGeneration && a.owner == b.owner &&
            DuelEventWire.same(a.installID, b.installID) && DuelEventWire.same(a.matchID, b.matchID) &&
            DuelEventWire.same(a.language, b.language) && DuelEventWire.same(a.matchFormat, b.matchFormat) &&
            DuelEventWire.same(a.timerPolicy, b.timerPolicy) && DuelEventWire.same(a.topicFilter, b.topicFilter) &&
            a.resumeAfterCursor == b.resumeAfterCursor
    }
}

struct DuelMatchEventBinding: Equatable {
    let id: UUID
    let providerID: UUID
    let request: DuelMatchEventRequest
    /// Server-authenticated Firebase participant UID; not the legacy install ID.
    let participantUID: String
    let serverGeneration: String

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.providerID == b.providerID && a.request == b.request &&
            DuelEventWire.same(a.participantUID, b.participantUID) && DuelEventWire.same(a.serverGeneration, b.serverGeneration)
    }
}

struct DuelMatchObservedEvent: Sendable {
    let bindingID: UUID
    /// Authenticated server-issued per-match monotonic event revision. It
    /// covers same-turn state changes. Arrival time or turn sequence alone
    /// cannot substitute for this value.
    let cursor: Int64
    let serverGeneration: String
    let latestServerGeneration: String?
    let latestServerRevision: Int64?
    let header: SupabaseSyncClient.RemoteDuelMatch
    let latestMove: SupabaseSyncClient.RemoteDuelMove?
}

/// Future transport seam. The implementation must use participant-authorized
/// header/latest events only, perform authenticated binding and verify a
/// coherent server revision. It owns listener cancellation/termination and
/// never polls a callable or reads the whole room to repair a gap.
struct DuelMatchEventProvider: Sendable {
    let id: UUID
    let bind: @MainActor @Sendable (DuelMatchEventRequest) -> DuelMatchEventBinding?
    let isCurrent: @MainActor @Sendable (DuelMatchEventBinding) -> Bool
    let events: @MainActor @Sendable (DuelMatchEventBinding) -> AsyncThrowingStream<DuelMatchObservedEvent, Error>
    /// Exact, idempotent listener cancel; it does not revoke participant authorization or settle the match.
    let cancel: @MainActor @Sendable (DuelMatchEventBinding) -> Void
}

private struct DuelMatchEventProviderKey: EnvironmentKey {
    static let defaultValue: DuelMatchEventProvider? = nil
}

extension EnvironmentValues {
    var duelMatchEventProvider: DuelMatchEventProvider? {
        get { self[DuelMatchEventProviderKey.self] }
        set { self[DuelMatchEventProviderKey.self] = newValue }
    }
}

enum DuelEventWire {
    static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    static func canonicalGeneration(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36, bytes[14] == 52, [56, 57, 97, 98].contains(Int(bytes[19])) else { return false }
        return UUID(uuidString: value).map { same($0.uuidString.lowercased(), value) } == true
    }
    static func launchingOwnerCurrent(_ frozen: WordGameMountedOwner?, actual: WordGameMountedOwner?) -> Bool {
        guard let frozen, frozen.kind == .adult else { return false }
        return frozen == actual
    }
    static func compactForm(_ form: String, lemma: Int64) -> Bool {
        guard lemma > 0, form.utf8.count <= 64 else { return false }
        if same(form, "en:w:\(lemma)") { return true }
        let prefix = Array("en:i:\(lemma):".utf8)
        let bytes = Array(form.utf8)
        guard bytes.starts(with: prefix) else { return false }
        let suffix = Array(bytes.dropFirst(prefix.count))
        return (1...9).contains(suffix.count) && suffix.allSatisfy { (48...57).contains(Int($0)) } &&
            (suffix.count == 1 || suffix[0] != 48)
    }
    static func optional(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return same(a, b)
        default: return false
        }
    }
    static func header(_ a: SupabaseSyncClient.RemoteDuelMatch,
                       _ b: SupabaseSyncClient.RemoteDuelMatch) -> Bool {
        same(a.id, b.id) && same(a.language, b.language) && same(a.mode, b.mode) &&
            same(a.timerPolicy, b.timerPolicy) && same(a.matchFormat, b.matchFormat) &&
            same(a.topicFilter, b.topicFilter) && same(a.player1Id, b.player1Id) &&
            optional(a.player2Id, b.player2Id) && same(a.status, b.status) &&
            optional(a.currentTurnPlayer, b.currentTurnPlayer) && same(a.requiredLetter, b.requiredLetter) &&
            a.turnSeq == b.turnSeq && a.turnDeadlineEpoch == b.turnDeadlineEpoch &&
            a.p1BankMs == b.p1BankMs && a.p2BankMs == b.p2BankMs &&
            a.p1Lives == b.p1Lives && a.p2Lives == b.p2Lives && a.minWordLength == b.minWordLength &&
            optional(a.winnerId, b.winnerId) && optional(a.endReason, b.endReason) &&
            optional(a.disputeReason, b.disputeReason) && optional(a.p1Reaction, b.p1Reaction) &&
            optional(a.p2Reaction, b.p2Reaction)
    }
    static func move(_ a: SupabaseSyncClient.RemoteDuelMove?, _ b: SupabaseSyncClient.RemoteDuelMove?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return same(a.id, b.id) && a.turnSeq == b.turnSeq &&
                same(a.playerId, b.playerId) && same(a.submittedText, b.submittedText) &&
                same(a.canonicalWord, b.canonicalWord) && a.lemmaEntryId == b.lemmaEntryId &&
                same(a.nextLetter, b.nextLetter) && a.accepted == b.accepted
        default: return false
        }
    }
}

struct DuelObservedEventHistory {
    enum Outcome: Equatable { case accepted, duplicate, rejected }
    private(set) var header: SupabaseSyncClient.RemoteDuelMatch?
    private(set) var moves: [SupabaseSyncClient.RemoteDuelMove] = []
    private(set) var cursor: Int64?
    private(set) var participantUID: String?
    private(set) var providerID: UUID?
    private(set) var serverGeneration: String?
    /// Initial server-required letter observed before any accepted move. A
    /// first latest-only turn 1 has no such evidence and cannot display a
    /// fully verified word chain. No guessed first letter or room backfill.
    private(set) var initialRequiredLetter: String?
    private var lastEvent: DuelMatchObservedEvent?
    private var observedEventCount = 0
    private(set) var held = false

    var isTerminal: Bool { header?.status == "finished" || header?.status == "voided" }

    mutating func hold() { held = true }

    mutating func consume(_ event: DuelMatchObservedEvent, binding: DuelMatchEventBinding) -> Outcome {
        guard !held, observedEventCount < 512, valid(event, binding: binding) else {
            held = true; return .rejected
        }
        observedEventCount += 1 // bounded even when a provider repeats identical events
        if let prior = lastEvent {
            if event.cursor == prior.cursor {
                guard DuelEventWire.header(event.header, prior.header),
                      DuelEventWire.move(event.latestMove, prior.latestMove),
                      DuelEventWire.optional(event.latestServerGeneration, prior.latestServerGeneration),
                      event.latestServerRevision == prior.latestServerRevision
                else { held = true; return .rejected }
                return .duplicate
            }
            let old = prior.header
            let next = event.header
            guard event.cursor > prior.cursor, !isTerminal,
                  sameRoom(old, next),
                  next.turnSeq >= old.turnSeq, next.turnSeq - old.turnSeq <= 1,
                  old.status != "active" || next.status != "waiting"
            else { held = true; return .rejected }
            if next.turnSeq == old.turnSeq, old.status == "active" {
                // Same-turn revision may be coalesced safe reaction metadata
                // or a terminal transition. It is never a new turn or a
                // rewrite of the committed play state.
                guard sameTurnCore(old, next) else { held = true; return .rejected }
            }
            if next.turnSeq > old.turnSeq {
                guard old.status == "active", next.status == "active",
                      let latest = event.latestMove,
                      DuelEventWire.optional(old.currentTurnPlayer, latest.playerId),
                      let rev = event.latestServerRevision, rev > prior.cursor, rev == event.cursor,
                      initialRequiredLetter != nil,
                      DuelChessClockPolicy(rawValue: old.timerPolicy) == nil || validChessMoveClock(old, next)
                else { held = true; return .rejected }
            }
        } else {
            // This screen displays a locally verified word chain. Sequence 1
            // alone lacks the initial required-letter/current-turn evidence
            // logged in the server's earlier active seq0 header.
            guard event.header.turnSeq == 0 else { held = true; return .rejected }
        }

        if event.header.status == "active", event.header.turnSeq == 0 {
            initialRequiredLetter = event.header.requiredLetter
        }
        if event.header.turnSeq == moves.count + 1, let latest = event.latestMove {
            guard event.latestServerRevision == event.cursor, initialRequiredLetter != nil,
                  !moves.contains(where: { DuelEventWire.same($0.id, latest.id) }) else {
                held = true; return .rejected
            }
            moves.append(latest)
        } else if event.header.turnSeq == moves.count {
            guard DuelEventWire.move(event.latestMove, moves.last),
                  lastEvent == nil || (DuelEventWire.optional(event.latestServerGeneration, lastEvent?.latestServerGeneration) &&
                      event.latestServerRevision == lastEvent?.latestServerRevision) else {
                held = true; return .rejected
            }
        } else {
            held = true; return .rejected
        }
        header = event.header
        cursor = event.cursor
        participantUID = binding.participantUID
        providerID = binding.providerID
        serverGeneration = binding.serverGeneration
        lastEvent = event
        return .accepted
    }

    private func valid(_ e: DuelMatchObservedEvent, binding b: DuelMatchEventBinding) -> Bool {
        let h = e.header, req = b.request
        let actor = b.participantUID
        func participant(_ id: String) -> Bool {
            DuelEventWire.same(id, h.player1Id) ||
                h.player2Id.map { DuelEventWire.same(id, $0) } == true
        }
        func letter(_ value: String) -> Bool {
            value.utf8.count == 1 && value.utf8.allSatisfy { (97...122).contains(Int($0)) }
        }
        guard e.bindingID == b.id, (1...9_007_199_254_740_991).contains(e.cursor),
              DuelEventWire.canonicalGeneration(b.serverGeneration),
              DuelEventWire.same(e.serverGeneration, b.serverGeneration),
              serverGeneration.map({ DuelEventWire.same($0, b.serverGeneration) }) ?? true,
              participantUID.map({ DuelEventWire.same($0, actor) }) ?? true,
              providerID.map({ $0 == b.providerID }) ?? true,
              !actor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, actor.utf8.count <= 128,
              !h.player1Id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              h.player1Id.utf8.count <= 128, participant(actor),
              h.player2Id.map({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.utf8.count <= 128 && !DuelEventWire.same($0, h.player1Id) }) ?? true,
              !h.id.isEmpty, h.id.utf8.count <= 128, DuelEventWire.same(h.id, req.matchID), h.language == "en",
              DuelEventWire.same(h.language, req.language), DuelEventWire.same(h.matchFormat, req.matchFormat),
              ["classic", "escalating", "three_lives"].contains(h.matchFormat),
              DuelEventWire.same(h.timerPolicy, req.timerPolicy),
              ["per_turn_60s", "per_turn_45s", "per_turn_30s", "chess_45s", "chess_30s"].contains(h.timerPolicy),
              DuelEventWire.same(h.topicFilter, req.topicFilter),
              ["waiting", "active", "finished", "voided"].contains(h.status),
              (0...512).contains(h.turnSeq), Int64(h.turnSeq) < e.cursor, (2...5).contains(h.minWordLength),
              letter(h.requiredLetter), (0...3).contains(h.p1Lives), (0...3).contains(h.p2Lives),
              h.p1BankMs >= 0, h.p2BankMs >= 0,
              DuelChessClockPolicy(rawValue: h.timerPolicy) == nil || h.hasValidChessBanks,
              h.turnDeadlineEpoch.map({ $0.isFinite && $0 >= 0 && $0 < Double(Int.max / 2) }) ?? true,
              h.currentTurnPlayer.map(participant) ?? true,
              h.winnerId.map(participant) ?? true else { return false }

        switch h.status {
        case "waiting":
            guard h.turnSeq == 0, h.winnerId == nil, h.endReason == nil else { return false }
        case "active":
            guard h.player2Id != nil, h.currentTurnPlayer != nil, (h.turnDeadlineEpoch ?? 0) > 0,
                  h.winnerId == nil, h.endReason == nil else { return false }
        case "finished":
            guard h.player2Id != nil, let winner = h.winnerId, participant(winner),
                  let reason = h.endReason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return false }
        case "voided":
            guard h.winnerId == nil, let reason = h.endReason,
                  !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        default: return false
        }
        if h.turnSeq == 0 {
            if let policy = DuelChessClockPolicy(rawValue: h.timerPolicy), h.status == "active",
                h.p1BankMs != policy.bankMs || h.p2BankMs != policy.bankMs { return false }
            return e.latestMove == nil && e.latestServerGeneration == nil && e.latestServerRevision == nil &&
                (h.status == "waiting" || h.status == "active" || e.cursor > 1)
        }
        guard let lastGeneration = e.latestServerGeneration,
              DuelEventWire.same(lastGeneration, b.serverGeneration),
              let lastRevision = e.latestServerRevision, lastRevision > Int64(h.turnSeq), lastRevision <= e.cursor,
              (h.status == "active" || lastRevision < e.cursor),
              let m = e.latestMove, m.turnSeq == h.turnSeq, m.accepted, h.player2Id != nil,
              DuelEventWire.same(m.id, "\(h.id):\(m.turnSeq)"), participant(m.playerId),
              let lemma = m.lemmaEntryId, DuelEventWire.compactForm(m.submittedText, lemma: lemma),
              letter(m.nextLetter), DuelEventWire.same(h.requiredLetter, m.nextLetter),
              DuelEventWire.same(m.canonicalWord, m.submittedText),
              h.status != "active" || !DuelEventWire.optional(h.currentTurnPlayer, m.playerId)
        else { return false }
        return true
    }

    private func sameTurnCore(_ old: SupabaseSyncClient.RemoteDuelMatch,
                              _ next: SupabaseSyncClient.RemoteDuelMatch) -> Bool {
        guard DuelEventWire.same(old.requiredLetter, next.requiredLetter),
              old.minWordLength == next.minWordLength, old.p1Lives == next.p1Lives,
              old.p2Lives == next.p2Lives
        else { return false }
        if DuelChessClockPolicy(rawValue: old.timerPolicy) != nil, next.status != "active" {
            guard old.turnDeadlineEpoch == next.turnDeadlineEpoch,
                  DuelEventWire.optional(old.currentTurnPlayer, next.currentTurnPlayer),
                  let active = old.currentTurnPlayer else { return false }
            let isP1 = DuelEventWire.same(active, old.player1Id)
            let oldBank = isP1 ? old.p1BankMs : old.p2BankMs
            let newBank = isP1 ? next.p1BankMs : next.p2BankMs
            guard (isP1 ? old.p2BankMs == next.p2BankMs : old.p1BankMs == next.p1BankMs),
                  newBank <= oldBank else { return false }
            if next.endReason == "timeout" {
                return next.status == "finished" && newBank == 0 &&
                    (isP1 ? DuelEventWire.optional(next.winnerId, old.player2Id) :
                        next.winnerId.map { DuelEventWire.same($0, old.player1Id) } == true)
            }
            return true
        }
        guard old.p1BankMs == next.p1BankMs, old.p2BankMs == next.p2BankMs else { return false }
        if next.status == "active" {
            return DuelEventWire.optional(old.currentTurnPlayer, next.currentTurnPlayer) &&
                old.turnDeadlineEpoch == next.turnDeadlineEpoch
        }
        // Terminal projection may omit clock/turn, but cannot substitute a
        // different value or alter the bank/lives/required letter.
        return (next.currentTurnPlayer == nil || DuelEventWire.optional(old.currentTurnPlayer, next.currentTurnPlayer)) &&
            (next.turnDeadlineEpoch == nil || old.turnDeadlineEpoch == next.turnDeadlineEpoch)
    }

    private func validChessMoveClock(_ old: SupabaseSyncClient.RemoteDuelMatch,
                                     _ next: SupabaseSyncClient.RemoteDuelMatch) -> Bool {
        guard let oldTurn = old.currentTurnPlayer, let newTurn = next.currentTurnPlayer,
              !DuelEventWire.same(oldTurn, newTurn),
              let oldDeadline = old.turnDeadlineEpoch, let newDeadline = next.turnDeadlineEpoch else { return false }
        let isP1 = DuelEventWire.same(oldTurn, old.player1Id)
        let priorBank = isP1 ? old.p1BankMs : old.p2BankMs
        let chargedBank = isP1 ? next.p1BankMs : next.p2BankMs
        let otherBank = isP1 ? old.p2BankMs : old.p1BankMs
        guard chargedBank > 0, chargedBank <= priorBank,
              otherBank == (isP1 ? next.p2BankMs : next.p1BankMs) else { return false }
        // Both deadlines carry server integer milliseconds. The new deadline
        // minus the next side's bank identifies the switch instant.
        let oldMs = Int64((oldDeadline * 1000).rounded())
        let newMs = Int64((newDeadline * 1000).rounded())
        let switchedAt = newMs - Int64(otherBank)
        return switchedAt >= oldMs - Int64(priorBank) &&
            oldMs - switchedAt == Int64(chargedBank)
    }

    private func sameRoom(_ a: SupabaseSyncClient.RemoteDuelMatch, _ b: SupabaseSyncClient.RemoteDuelMatch) -> Bool {
        DuelEventWire.same(a.id, b.id) && DuelEventWire.same(a.language, b.language) &&
            DuelEventWire.same(a.mode, b.mode) && DuelEventWire.same(a.matchFormat, b.matchFormat) &&
            DuelEventWire.same(a.timerPolicy, b.timerPolicy) && DuelEventWire.same(a.topicFilter, b.topicFilter) &&
            DuelEventWire.same(a.player1Id, b.player1Id) &&
            (a.player2Id == nil || DuelEventWire.optional(a.player2Id, b.player2Id))
    }
}
