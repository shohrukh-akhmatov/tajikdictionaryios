import Foundation
import SwiftUI

struct OnlineReservationState: Equatable, Sendable {
    let ticketGeneration: String
    let reservationId: String
    let opponentAlias: String
    let yourReady: Bool
    let opponentReady: Bool
    let expiresAtMs: Int64
    let startAuthorized: Bool
}

struct OnlineFriendInvite: Equatable, Sendable {
    let code: String
    let expiresAtMs: Int64
}

/// Live Firebase matchmaking & reservation client used by DuelsHubView.
@MainActor
final class FirebaseRankedQueueProvider: RankedQueueService {
    static let shared = FirebaseRankedQueueProvider()

    private var ticketByGeneration: [UUID: String] = [:]
    private var lastReservationByGeneration: [UUID: OnlineReservationState] = [:]
    private var lastInstallId: String = ""

    private init() {}

    func setInstallId(_ installId: String) {
        lastInstallId = installId
    }

    func reservation(for key: RankedQueueKey) -> OnlineReservationState? {
        lastReservationByGeneration[key.generation]
    }

    private func callMatchmake(_ body: [String: Any]) async -> [String: Any]? {
        guard let encoded = try? JSONSerialization.data(withJSONObject: body),
              let data = await SupabaseSyncClient.shared.duelRawMatchmakeData(bodyJSON: encoded),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private func decodeReservation(_ obj: [String: Any]) -> OnlineReservationState? {
        guard let status = obj["status"] as? String,
              status == "reservation" || status == "both_ready",
              let ticket = obj["ticketGeneration"] as? String,
              let reservationId = obj["reservationId"] as? String,
              let alias = obj["opponentAlias"] as? String,
              let yourReady = obj["yourReady"] as? Bool,
              let oppReady = obj["opponentReady"] as? Bool,
              let expires = (obj["expiresAtMs"] as? NSNumber)?.int64Value else {
            return nil
        }
        let startAuth = (obj["startAuthorized"] as? Bool) ?? false
        return OnlineReservationState(
            ticketGeneration: ticket,
            reservationId: reservationId,
            opponentAlias: alias,
            yourReady: yourReady,
            opponentReady: oppReady,
            expiresAtMs: expires,
            startAuthorized: startAuth
        )
    }

    func enqueue(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard admits(), !lastInstallId.isEmpty else { return .unconfirmed }
        _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
        let body: [String: Any] = [
            "action": "enqueue",
            "installId": lastInstallId,
            "opId": key.generation.uuidString.lowercased(),
            "language": "en",
            "timerPolicy": "per_turn_30s",
            "matchFormat": key.matchFormat,
            "championship": false,
        ]
        guard let obj = await callMatchmake(body), admits() else {
            return .unconfirmed
        }
        return await handleReply(key: key, obj: obj)
    }

    func observe(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard admits(), let ticket = ticketByGeneration[key.generation], !lastInstallId.isEmpty else {
            return .unconfirmed
        }
        _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
        let body: [String: Any] = [
            "action": "status",
            "installId": lastInstallId,
            "ticketGeneration": ticket,
        ]
        guard let obj = await callMatchmake(body), admits() else {
            return .unconfirmed
        }
        return await handleReply(key: key, obj: obj)
    }

    func cancel(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        guard let ticket = ticketByGeneration[key.generation], !lastInstallId.isEmpty else {
            lastReservationByGeneration.removeValue(forKey: key.generation)
            return .cleared(key)
        }
        let body: [String: Any] = [
            "action": "cancel",
            "installId": lastInstallId,
            "ticketGeneration": ticket,
        ]
        guard let obj = await callMatchmake(body) else {
            return .unconfirmed
        }
        let status = obj["status"] as? String
        if status == "cancelled" || status == "declined" {
            ticketByGeneration.removeValue(forKey: key.generation)
            lastReservationByGeneration.removeValue(forKey: key.generation)
            return .cleared(key)
        }
        return .unconfirmed
    }

    func recover(_ key: RankedQueueKey, admits: @escaping @MainActor () -> Bool) async -> RankedQueueReply {
        await cancel(key, admits: admits)
    }

    func sendReady(_ key: RankedQueueKey) async -> RankedQueueReply {
        guard let res = lastReservationByGeneration[key.generation], !lastInstallId.isEmpty else {
            return .unconfirmed
        }
        _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
        let body: [String: Any] = [
            "action": "ready",
            "installId": lastInstallId,
            "ticketGeneration": res.ticketGeneration,
            "reservationId": res.reservationId,
        ]
        guard let obj = await callMatchmake(body) else {
            return .unconfirmed
        }
        return await handleReply(key: key, obj: obj)
    }

    func sendDecline(_ key: RankedQueueKey) async -> RankedQueueReply {
        guard let res = lastReservationByGeneration[key.generation], !lastInstallId.isEmpty else {
            return .cleared(key)
        }
        let body: [String: Any] = [
            "action": "decline",
            "installId": lastInstallId,
            "ticketGeneration": res.ticketGeneration,
            "reservationId": res.reservationId,
        ]
        guard let obj = await callMatchmake(body) else {
            return .unconfirmed
        }
        if (obj["status"] as? String) == "declined" {
            ticketByGeneration.removeValue(forKey: key.generation)
            lastReservationByGeneration.removeValue(forKey: key.generation)
            return .cleared(key)
        }
        return .unconfirmed
    }

    private func handleReply(key: RankedQueueKey, obj: [String: Any]) async -> RankedQueueReply {
        guard let status = obj["status"] as? String else { return .unconfirmed }
        if let ticket = obj["ticketGeneration"] as? String {
            ticketByGeneration[key.generation] = ticket
        }
        switch status {
        case "queued":
            lastReservationByGeneration.removeValue(forKey: key.generation)
            return .waiting(key)
        case "cancelled", "declined":
            ticketByGeneration.removeValue(forKey: key.generation)
            lastReservationByGeneration.removeValue(forKey: key.generation)
            return .cleared(key)
        case "reservation", "both_ready":
            guard let res = decodeReservation(obj) else { return .unconfirmed }
            lastReservationByGeneration[key.generation] = res
            if status == "both_ready" && res.startAuthorized {
                let env = await SupabaseSyncClient.shared.duelFetchMatchStateEnvelope(matchId: res.reservationId)
                if let match = env.match {
                    ticketByGeneration.removeValue(forKey: key.generation)
                    lastReservationByGeneration.removeValue(forKey: key.generation)
                    return .matched(key, match)
                }
            }
            return .waiting(key)
        default:
            return .unconfirmed
        }
    }

    // MARK: - Friend Invite Code Duels

    func createFriendInvite(installId: String, format: String = "classic") async -> OnlineFriendInvite? {
        _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
        let body: [String: Any] = [
            "action": "create_friend_invite",
            "installId": installId,
            "matchFormat": format,
        ]
        guard let obj = await callMatchmake(body),
              (obj["status"] as? String) == "waiting",
              let code = obj["code"] as? String,
              let expires = (obj["expiresAtMs"] as? NSNumber)?.int64Value else {
            return nil
        }
        return OnlineFriendInvite(code: code, expiresAtMs: expires)
    }

    func pollFriendInvite(code: String) async -> (status: String, match: SupabaseSyncClient.RemoteDuelMatch?) {
        let body: [String: Any] = [
            "action": "preview_friend_invite",
            "code": code,
        ]
        guard let obj = await callMatchmake(body),
              let status = obj["status"] as? String else {
            return ("error", nil)
        }
        if status == "matched", let matchId = obj["matchId"] as? String {
            let env = await SupabaseSyncClient.shared.duelFetchMatchStateEnvelope(matchId: matchId)
            return ("matched", env.match)
        }
        return (status, nil)
    }

    func joinFriendInvite(installId: String, code: String) async -> (match: SupabaseSyncClient.RemoteDuelMatch?, error: String?) {
        _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
        let body: [String: Any] = [
            "action": "join_friend_invite",
            "installId": installId,
            "code": code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
        ]
        guard let obj = await callMatchmake(body) else {
            return (nil, "Could not join invite right now.")
        }
        if let err = obj["error"] as? String, !err.isEmpty {
            return (nil, err)
        }
        guard (obj["status"] as? String) == "matched", let matchId = obj["matchId"] as? String else {
            return (nil, "Invite is no longer available.")
        }
        let env = await SupabaseSyncClient.shared.duelFetchMatchStateEnvelope(matchId: matchId)
        return (env.match, env.match == nil ? "Match is still starting. Please try again." : nil)
    }

    func cancelFriendInvite(code: String) async {
        _ = await callMatchmake([
            "action": "cancel_friend_invite",
            "code": code,
        ])
    }
}

/// Polls `duelFetchMatchState` every 1.2s for active participant matches and emits
/// strict `DuelMatchObservedEvent` values into `DuelMatchView`.
enum FirebaseDuelMatchEventProviderFactory {
    private static let providerUUID = UUID(uuidString: "9b54f110-7c4d-4d8a-9b30-2c4e1a5f0001")!

    @MainActor
    static func make() -> DuelMatchEventProvider {
        let cancelledIDs = CancelledBindingBox()
        return DuelMatchEventProvider(
            id: providerUUID,
            bind: { request in
                let uid = FirebaseOnlineIdentityManager.shared.currentUID(profileId: request.owner.profileID)
                    ?? ""
                guard !uid.isEmpty, DuelEventWire.canonicalGeneration(request.matchID) else {
                    return nil
                }
                return DuelMatchEventBinding(
                    id: UUID(),
                    providerID: providerUUID,
                    request: request,
                    participantUID: uid,
                    serverGeneration: request.matchID
                )
            },
            isCurrent: { binding in
                !cancelledIDs.contains(binding.id)
            },
            events: { binding in
                AsyncThrowingStream { continuation in
                    let task = Task {
                        var lastEmittedRev: Int64 = -1
                        var lastEmittedSeq: Int = -1
                        var consecutiveErrors = 0
                        while !Task.isCancelled && !cancelledIDs.contains(binding.id) {
                            _ = await FirebaseAppCheckTokenBox.shared.refreshToken()
                            let env = await SupabaseSyncClient.shared.duelFetchMatchStateEnvelope(matchId: binding.request.matchID)
                            if Task.isCancelled || cancelledIDs.contains(binding.id) { break }
                            if let match = env.match,
                               let rev = env.serverRevision,
                               let gen = env.serverGeneration {
                                consecutiveErrors = 0
                                if rev != lastEmittedRev {
                                    if match.turnSeq > lastEmittedSeq,
                                       lastEmittedSeq >= 0,
                                       let latestRev = env.latestRevision,
                                       latestRev < rev,
                                       let latestMove = env.lastMove {
                                        let turnHeader = SupabaseSyncClient.RemoteDuelMatch(
                                            id: match.id, language: match.language, mode: match.mode,
                                            timerPolicy: match.timerPolicy, matchFormat: match.matchFormat,
                                            topicFilter: match.topicFilter, player1Id: match.player1Id,
                                            player2Id: match.player2Id, status: "active",
                                            currentTurnPlayer: match.currentTurnPlayer,
                                            requiredLetter: match.requiredLetter, turnSeq: match.turnSeq,
                                            turnDeadlineEpoch: match.turnDeadlineEpoch,
                                            p1BankMs: match.p1BankMs, p2BankMs: match.p2BankMs,
                                            p1Lives: match.p1Lives, p2Lives: match.p2Lives,
                                            minWordLength: match.minWordLength, winnerId: nil,
                                            endReason: nil, disputeReason: nil,
                                            p1Reaction: nil, p2Reaction: nil
                                        )
                                        continuation.yield(DuelMatchObservedEvent(
                                            bindingID: binding.id,
                                            cursor: latestRev,
                                            serverGeneration: gen,
                                            latestServerGeneration: gen,
                                            latestServerRevision: latestRev,
                                            header: turnHeader,
                                            latestMove: latestMove
                                        ))
                                    }
                                    lastEmittedRev = rev
                                    lastEmittedSeq = match.turnSeq
                                    let observed = DuelMatchObservedEvent(
                                        bindingID: binding.id,
                                        cursor: rev,
                                        serverGeneration: gen,
                                        latestServerGeneration: env.lastMove != nil ? gen : nil,
                                        latestServerRevision: env.latestRevision,
                                        header: match,
                                        latestMove: env.lastMove
                                    )
                                    continuation.yield(observed)
                                }
                                if match.status == "finished" || match.status == "voided" {
                                    continuation.finish()
                                    return
                                }
                            } else {
                                consecutiveErrors += 1
                                if consecutiveErrors >= 10 {
                                    continuation.finish()
                                    return
                                }
                            }
                            let sleepMs = consecutiveErrors == 0 ? 1200 : min(4000, 1200 + consecutiveErrors * 400)
                            do {
                                try await Task.sleep(for: .milliseconds(sleepMs))
                            } catch {
                                break
                            }
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        task.cancel()
                    }
                }
            },
            cancel: { binding in
                cancelledIDs.insert(binding.id)
            }
        )
    }
}

private final class CancelledBindingBox: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<UUID> = []

    func insert(_ id: UUID) {
        lock.withLock { ids.insert(id) }
    }

    func contains(_ id: UUID) -> Bool {
        lock.withLock { ids.contains(id) }
    }
}
