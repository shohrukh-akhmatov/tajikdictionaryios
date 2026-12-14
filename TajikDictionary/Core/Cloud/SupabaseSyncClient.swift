import CryptoKit
import Foundation

struct RemoteEconomyConfig: Codable, Sendable {
    var inviterRewardCoins: Int = 30
    var inviteeRewardCoins: Int = 30
    var monthlyReferralCap: Int = 5
    var attributionWindowDays: Int = 14
    var dailyCoinCap: Int = 50
    var hintCostCoins: Int = 5
    var referralEnabled: Bool = true
    var dailyDueCap: Int = 25
    var newUserAdGraceDays: Int = 3
    var newUserAdGraceSessions: Int = 5
    var interstitialMaxPerDay: Int = 4
    var duelLeaguesEnabled: Bool = false
}

struct ReferralSummary: Sendable {
    let code: String
    let balance: Int
    let qualifiedCount: Int
    let pendingCount: Int
}

struct StudyBuddyStatus: Sendable {
    var buddyCode: String
    var displayAlias: String = ""
    var weeklyActiveDays: Int = 0
    var weeklyGoalDays: Int = 3
    var partnerInstallId: String = ""
    var partnerCode: String = ""
    var partnerAlias: String = ""
    var partnerActiveDays: Int = 0
    var partnerGoalDays: Int = 3
    var lastNudgeNote: String = ""
    var canNudgeToday: Bool = true
}

struct AiAssistantResponse: Sendable {
    let source: String
    let label: String
    let text: String
}

/// Zero-PII HTTP client for ZABONOMUZ's Supabase project (`ieefeasxkdnvbjdhqbzz`).
actor SupabaseSyncClient {
    static let shared = SupabaseSyncClient()
    static let supabaseURL = "https://ieefeasxkdnvbjdhqbzz.supabase.co"
    static let supabaseAnonKey =
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImllZWZlYXN4a2RudmJqZGhxYnp6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY5MTYyMjQsImV4cCI6MjExMjQ5MjIyNH0.doCiXqjMkItcsPrcyfMNNMrUtXNW6QDsHlfnAAEwL4k"

    private(set) var cachedConfig = RemoteEconomyConfig()

    static func sha256Hex(_ raw: String) -> String {
        let data = Data(raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().utf8)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256RawHex(_ raw: String) -> String {
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    func fetchRemoteConfigCached(settings: SettingsStore) async -> RemoteEconomyConfig {
        let now = Date().timeIntervalSince1970
        let cachedRaw = settings.remoteConfigCacheJson
        if !cachedRaw.isEmpty, let data = cachedRaw.data(using: .utf8),
           let parsed = parseRemoteConfigData(data) {
            cachedConfig = parsed
            if now - settings.remoteConfigFetchedAtEpoch < 86_400 {
                return parsed
            }
        }
        guard let fresh = await get(path: "/rest/v1/remote_config?select=key,value_json"),
              let parsed = parseRemoteConfigData(fresh),
              let rawStr = String(data: fresh, encoding: .utf8) else {
            return cachedConfig
        }
        cachedConfig = parsed
        settings.remoteConfigCacheJson = rawStr
        settings.remoteConfigFetchedAtEpoch = now
        return parsed
    }

    private func parseRemoteConfigData(_ data: Data) -> RemoteEconomyConfig? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        var cfg = cachedConfig
        for item in arr {
            guard let key = item["key"] as? String else { continue }
            if key == "duel_leagues_enabled" {
                if let enabled = item["value_json"] as? Bool {
                    cfg.duelLeaguesEnabled = enabled
                }
                continue
            }
            guard let v = item["value_json"] as? [String: Any] else { continue }
            switch key {
            case "economy":
                cfg.inviterRewardCoins = (v["inviter_reward_coins"] as? Int) ?? cfg.inviterRewardCoins
                cfg.inviteeRewardCoins = (v["invitee_reward_coins"] as? Int) ?? cfg.inviteeRewardCoins
                cfg.monthlyReferralCap = (v["monthly_referral_cap"] as? Int) ?? cfg.monthlyReferralCap
                cfg.attributionWindowDays = (v["attribution_window_days"] as? Int) ?? cfg.attributionWindowDays
                cfg.dailyCoinCap = (v["daily_coin_cap"] as? Int) ?? cfg.dailyCoinCap
                cfg.hintCostCoins = (v["hint_cost_coins"] as? Int) ?? cfg.hintCostCoins
                cfg.referralEnabled = (v["referral_enabled"] as? Bool) ?? cfg.referralEnabled
            case "learning":
                cfg.dailyDueCap = (v["daily_due_cap"] as? Int) ?? cfg.dailyDueCap
            case "ads":
                cfg.newUserAdGraceDays = (v["new_user_ad_grace_days"] as? Int) ?? cfg.newUserAdGraceDays
                cfg.newUserAdGraceSessions = (v["new_user_ad_grace_sessions"] as? Int) ?? cfg.newUserAdGraceSessions
                cfg.interstitialMaxPerDay = (v["interstitial_max_per_day"] as? Int) ?? cfg.interstitialMaxPerDay
            default: break
            }
        }
        return cfg
    }

    func fetchRemoteConfig() async -> RemoteEconomyConfig {
        guard let data = await get(path: "/rest/v1/remote_config?select=key,value_json"),
              let cfg = parseRemoteConfigData(data) else {
            return cachedConfig
        }
        cachedConfig = cfg
        return cfg
    }

    func getOrCreateReferralCode(installId: String) async -> ReferralSummary? {
        guard let data = await post(path: "/rest/v1/rpc/get_or_create_referral_code", body: ["p_install_id": installId]),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = arr.first else { return nil }
        return ReferralSummary(
            code: (first["code"] as? String) ?? "",
            balance: (first["balance"] as? Int) ?? 0,
            qualifiedCount: (first["qualified_count"] as? Int) ?? 0,
            pendingCount: (first["pending_count"] as? Int) ?? 0
        )
    }

    func trackReferralEvent(code: String, actorInstallId: String?, eventType: String) async -> Bool {
        var body: [String: Any] = ["p_code": code, "p_event_type": eventType]
        body["p_actor_install_id"] = actorInstallId ?? NSNull()
        return await post(path: "/rest/v1/rpc/track_referral_event", body: body) != nil
    }

    func activateQualifiedReferral(inviteeInstallId: String, code: String, promptsCompleted: Int) async -> Bool {
        let body: [String: Any] = [
            "p_invitee_install_id": inviteeInstallId,
            "p_code": code,
            "p_prompts_completed": promptsCompleted,
        ]
        guard let data = await post(path: "/rest/v1/rpc/activate_qualified_referral", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["credited"] as? Bool) ?? false
    }

    struct CoinRpcResult: Sendable {
        let reachable: Bool
        let ok: Bool
        let reason: String?
    }

    func recordCoinTransactionDetailed(
        installId: String,
        amount: Int,
        kind: String,
        reason: String,
        idempotencyKey: String
    ) async -> CoinRpcResult {
        let body: [String: Any] = [
            "p_install_id": installId,
            "p_amount": amount,
            "p_kind": kind,
            "p_reason": reason,
            "p_idempotency_key": idempotencyKey,
        ]
        guard let data = await post(path: "/rest/v1/rpc/record_coin_transaction", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return CoinRpcResult(reachable: false, ok: false, reason: nil)
        }
        return CoinRpcResult(
            reachable: true,
            ok: (obj["ok"] as? Bool) ?? false,
            reason: obj["reason"] as? String
        )
    }

    struct BatchCoinItem: Sendable {
        let idempotencyKey: String
        let amount: Int
        let kind: String
        let reason: String
    }

    func recordCoinTransactionsBatch(installId: String, items: [BatchCoinItem]) async -> [String: Bool]? {
        if items.isEmpty { return [:] }
        let payloadItems: [[String: Any]] = items.map {
            [
                "idempotency_key": $0.idempotencyKey,
                "amount": $0.amount,
                "kind": $0.kind,
                "reason": $0.reason,
            ]
        }
        let body: [String: Any] = ["p_install_id": installId, "p_items": payloadItems]
        guard let data = await post(path: "/rest/v1/rpc/record_coin_transactions_batch", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["ok"] as? Bool) == true,
              let results = obj["results"] as? [[String: Any]] else {
            return nil
        }
        var out: [String: Bool] = [:]
        for r in results {
            if let k = r["idempotency_key"] as? String, !k.isEmpty {
                out[k] = (r["ok"] as? Bool) ?? false
            }
        }
        return out
    }

    func recordCoinTransaction(installId: String, amount: Int, kind: String, reason: String, idempotencyKey: String) async -> Bool {
        await recordCoinTransactionDetailed(
            installId: installId,
            amount: amount,
            kind: kind,
            reason: reason,
            idempotencyKey: idempotencyKey
        ).ok
    }

    func submitContentFeedback(installId: String?, entryId: Int64?, headword: String?, feedbackType: String, payload: [String: Any]) async -> Bool {
        var body: [String: Any] = ["p_feedback_type": feedbackType, "p_payload": payload]
        body["p_install_id"] = installId ?? NSNull()
        body["p_entry_id"] = entryId ?? NSNull()
        body["p_headword"] = headword ?? NSNull()
        return await post(path: "/rest/v1/rpc/submit_content_feedback", body: body) != nil
    }

    func pushSyncSnapshot(syncCode: String, payloadJson: [String: Any]) async -> Bool {
        let body: [String: Any] = [
            "p_sync_code_hash": Self.sha256Hex(syncCode),
            "p_payload_json": payloadJson,
        ]
        return await post(path: "/rest/v1/rpc/push_sync_snapshot", body: body) != nil
    }

    func pushSyncSnapshot(syncCode: String, payloadData: Data) async -> Bool {
        guard let payloadJson = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return false
        }
        return await pushSyncSnapshot(syncCode: syncCode, payloadJson: payloadJson)
    }

    enum PullResult {
        case success(Data)
        case notFound
        case unreachable
    }

    func pullSyncSnapshot(syncCode: String) async -> PullResult {
        let body: [String: Any] = ["p_sync_code_hash": Self.sha256Hex(syncCode)]
        guard let data = await post(path: "/rest/v1/rpc/pull_sync_snapshot", body: body) else {
            return .unreachable
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (obj["found"] as? Bool) == true,
              let payload = obj["payload"],
              let payloadData = try? JSONSerialization.data(withJSONObject: payload) else {
            return .notFound
        }
        return .success(payloadData)
    }

    func askAiAssistant(
        action: String,
        headword: String,
        targetLang: String,
        baseLang: String,
        pos: String?,
        translations: [String],
        example: String?,
        learnerLevel: String,
        learnerGoal: String,
        userInput: String? = nil,
        compareWith: String? = nil,
        scenario: String? = nil,
        turnIndex: Int = 0,
        grammarTopicId: String? = nil,
        grammarRule: String? = nil,
        rubric: [String] = [],
        modelAnswer: String? = nil
    ) async -> AiAssistantResponse {
        let body: [String: Any] = [
            "action": action,
            "headword": headword,
            "targetLang": targetLang,
            "baseLang": baseLang,
            "pos": pos ?? "",
            "translations": translations,
            "example": example ?? "",
            "learnerLevel": learnerLevel,
            "learnerGoal": learnerGoal,
            "userInput": userInput ?? "",
            "compareWith": compareWith ?? "",
            "scenario": scenario ?? "cafe",
            "turnIndex": turnIndex,
            "grammarTopicId": grammarTopicId ?? "",
            "grammarRule": grammarRule ?? "",
            "rubric": rubric,
            "modelAnswer": modelAnswer ?? "",
        ]
        if let data = await post(path: "/functions/v1/ai-assistant", body: body),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = obj["text"] as? String, !text.isEmpty {
            return AiAssistantResponse(
                source: (obj["source"] as? String) ?? "ai_grounded",
                label: (obj["label"] as? String) ?? "AI Assistant",
                text: text
            )
        }
        return Self.offlineGroundedFallback(
            action: action,
            headword: headword,
            pos: pos,
            translations: translations,
            example: example,
            baseLang: baseLang,
            learnerLevel: learnerLevel,
            learnerGoal: learnerGoal,
            userInput: userInput,
            compareWith: compareWith,
            scenario: scenario ?? "cafe",
            targetLang: targetLang,
            rubric: rubric,
            modelAnswer: modelAnswer,
            grammarRule: grammarRule
        )
    }

    // MARK: - 1-on-1 Study Buddy (anonymous codes, zero PII)

    func upsertStudyBuddyProfile(
        installId: String,
        buddyCode: String,
        displayAlias: String,
        weeklyActiveDays: Int,
        weeklyGoalDays: Int,
        lastActiveDay: String?
    ) async -> StudyBuddyStatus? {
        let body: [String: Any] = [
            "p_install_id": installId,
            "p_buddy_code": buddyCode,
            "p_display_alias": displayAlias,
            "p_weekly_active_days": weeklyActiveDays,
            "p_weekly_goal_days": weeklyGoalDays,
            "p_last_active_day": lastActiveDay ?? NSNull(),
        ]
        guard let data = await post(path: "/rest/v1/rpc/upsert_study_buddy_profile", body: body),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let o = arr.first else { return nil }
        return StudyBuddyStatus(
            buddyCode: (o["buddy_code"] as? String) ?? buddyCode,
            displayAlias: (o["display_alias"] as? String) ?? displayAlias,
            weeklyActiveDays: (o["weekly_active_days"] as? Int) ?? weeklyActiveDays,
            weeklyGoalDays: (o["weekly_goal_days"] as? Int) ?? weeklyGoalDays
        )
    }

    func linkStudyBuddy(myInstallId: String, partnerBuddyCode: String) async -> StudyBuddyStatus? {
        let body: [String: Any] = [
            "p_my_install_id": myInstallId,
            "p_partner_buddy_code": partnerBuddyCode,
        ]
        guard let data = await post(path: "/rest/v1/rpc/link_study_buddy", body: body),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let o = arr.first else { return nil }
        return StudyBuddyStatus(
            buddyCode: partnerBuddyCode,
            partnerInstallId: (o["partner_install_id"] as? String) ?? "",
            partnerCode: (o["partner_code"] as? String) ?? "",
            partnerAlias: (o["partner_alias"] as? String) ?? "Buddy",
            partnerActiveDays: (o["partner_active_days"] as? Int) ?? 0,
            partnerGoalDays: (o["partner_goal_days"] as? Int) ?? 3,
            lastNudgeNote: (o["last_nudge_note"] as? String) ?? "",
            canNudgeToday: (o["can_nudge_today"] as? Bool) ?? true
        )
    }

    func sendBuddyNudge(fromInstallId: String, toInstallId: String, note: String = "Keep going — 1 card today!") async -> Bool {
        let body: [String: Any] = [
            "p_from_install_id": fromInstallId,
            "p_to_install_id": toInstallId,
            "p_note": note,
        ]
        guard let data = await post(path: "/rest/v1/rpc/send_buddy_nudge", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["sent"] as? Bool) ?? false
    }

    /// Opt-in, aggregate-only funnel event (hashed install id, no PII).
    func logAnonymousFunnelEvent(installId: String, eventName: String, props: [String: String] = [:]) async -> Bool {
        let body: [String: Any] = [
            "install_hash": String(Self.sha256Hex(installId).prefix(24)),
            "event_name": eventName,
            "props": props,
        ]
        return await post(path: "/rest/v1/anonymous_funnel_events", body: body) != nil
    }

    static func offlineGroundedFallback(
        action: String,
        headword: String,
        pos: String?,
        translations: [String],
        example: String?,
        baseLang: String,
        learnerLevel: String,
        learnerGoal: String,
        userInput: String?,
        compareWith: String?,
        scenario: String = "cafe",
        targetLang: String = "en",
        rubric: [String] = [],
        modelAnswer: String? = nil,
        grammarRule: String? = nil
    ) -> AiAssistantResponse {
        let meanings = translations.isEmpty ? "—" : translations.joined(separator: ", ")
        let text: String
        if action == "grammar_write_coach" {
            let words = userInput?.split(whereSeparator: { $0.isWhitespace }).count ?? 0
            let checklist = rubric.isEmpty ? "" : "\nChecklist:\n" + rubric.map { "• \($0)" }.joined(separator: "\n")
            let ruleLine = (grammarRule?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? "\nRule reminder: \(String(grammarRule!.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180)))"
                : ""
            let modelLine = (modelAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? "\nModel pattern: \(modelAnswer!)"
                : ""
            text = "Draft (\(words) words) received for \(headword) (\(learnerLevel)).\(checklist)\(ruleLine)\(modelLine)"
        } else if action == "roleplay" {
            let promptLine = targetLang == "ru" ? "Здравствуйте! Как я могу вам помочь?" : "Hello! How can I help you today?"
            let praise = (userInput?.isEmpty == false) ? "✓ Good line: \"\(userInput!)\".\n\n" : ""
            text = "\(praise)✍️ WRITTEN ROLE-PLAY — \(scenario.uppercased())\nPartner: \"\(promptLine)\"\n💡 Try answering with 1 short written sentence using \"\(headword)\"."
        } else if action == "explain_mistake" {
            let expected = (compareWith?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? compareWith! : nil)
                ?? translations.first
                ?? headword
            let attempt = userInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let exLine = (example?.isEmpty == false) ? "\nVerified example: \(example!)" : ""
            if !attempt.isEmpty,
               abs(attempt.count - expected.count) <= 2,
               attempt.lowercased().prefix(2) == expected.lowercased().prefix(2) {
                text = "You wrote \"\(attempt)\" — very close to \"\(expected)\" for \"\(headword)\". Check the exact spelling.\(exLine)"
            } else {
                let shownAttempt = attempt.isEmpty ? "—" : attempt
                text = "For \"\(headword)\" (\(pos ?? "word"): \(meanings)), this prompt expects \"\(expected)\" rather than \"\(shownAttempt)\".\(exLine)"
            }
        } else if action == "compare", let compareWith, !compareWith.isEmpty {
            text = "\"\(headword)\" (\(pos ?? "word"): \(meanings)) vs \"\(compareWith)\" — focus on the verified primary meaning \"\(translations.first ?? "")\" for \(learnerGoal)."
        } else if action == "correct", let userInput, !userInput.isEmpty {
            if userInput.localizedCaseInsensitiveContains(headword) {
                text = "Nice sentence using \"\(headword)\" (\(meanings)). Check word order for level \(learnerLevel)."
            } else {
                let exLine = (example?.isEmpty == false) ? "\nVerified example: \(example!)" : ""
                text = "Try placing \"\(headword)\" (\(meanings)) directly in your sentence.\(exLine)"
            }
        } else if baseLang == "ru" {
            let exLine = (example?.isEmpty == false) ? "\nПример: \(example!)" : ""
            let goalLabel = learnerGoal.isEmpty ? "общение" : learnerGoal
            text = "«\(headword)» (\(pos ?? "слово"), ~\(learnerLevel)): проверенные значения — \(meanings).\(exLine)\nСовет: составьте одну короткую фразу для цели «\(goalLabel)»."
        } else if baseLang == "uz" {
            let exLine = (example?.isEmpty == false) ? "\nMisol: \(example!)" : ""
            text = "«\(headword)» (\(pos ?? "soʻz"), ~\(learnerLevel)): tasdiqlangan maʼnolari — \(meanings).\(exLine)\nMaslahat: bugun shu soʻz bilan bitta qisqa gap tuzing."
        } else {
            let exLine = (example?.isEmpty == false) ? "\nExample: \(example!)" : ""
            text = "\"\(headword)\" (\(pos ?? "word"), ~\(learnerLevel)): verified meanings are \(meanings).\(exLine)\nTip: recall it once in a short phrase today."
        }
        return AiAssistantResponse(
            source: "offline_grounded",
            label: action == "roleplay"
                ? "Written Role-Play Coach"
                : (action == "grammar_write_coach" ? "AI Writing Coach (Offline)" : "AI Assistant (Offline Verified)"),
            text: text
        )
    }

    struct RemoteDuelMatch: Sendable, Identifiable {
        let id: String
        let language: String
        let mode: String
        let timerPolicy: String
        let matchFormat: String
        let topicFilter: String
        let player1Id: String
        let player2Id: String?
        let status: String
        let currentTurnPlayer: String?
        let requiredLetter: String
        let turnSeq: Int
        let turnDeadlineEpoch: TimeInterval?
        let p1BankMs: Int
        let p2BankMs: Int
        let p1Lives: Int
        let p2Lives: Int
        let minWordLength: Int
        let winnerId: String?
        let endReason: String?
        let disputeReason: String?
        let p1Reaction: String?
        let p2Reaction: String?
    }

    struct RemoteDuelMove: Sendable, Identifiable {
        let id: String
        let turnSeq: Int
        let playerId: String
        let submittedText: String
        let canonicalWord: String
        let lemmaEntryId: Int64?
        let nextLetter: String
        let accepted: Bool
    }

    struct DuelMatchmakeResult: Sendable {
        let status: String
        let code: String
        let match: RemoteDuelMatch?
        let error: String?
    }

    struct DuelSubmitResult: Sendable {
        let outcome: String
        let move: RemoteDuelMove?
        let match: RemoteDuelMatch?
    }

    struct DuelLeagueEntry: Sendable, Identifiable {
        var id: String { aliasTag }
        let aliasTag: String
        let isMe: Bool
        let rating: Double
        let matchesPlayed: Int
        let wins: Int
        let division: String
    }

    struct DuelLeagueCohort: Sendable {
        let seasonId: String
        let myRating: Double
        let myDivision: String
        let myMatches: Int
        let myWins: Int
        let leagueOptOut: Bool
        let cohort: [DuelLeagueEntry]
    }

    private func parseIsoEpoch(_ iso: String?) -> TimeInterval? {
        guard let iso, !iso.isEmpty else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: iso) { return d.timeIntervalSince1970 }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: iso)?.timeIntervalSince1970
    }

    private func parseMatch(_ o: [String: Any]?) -> RemoteDuelMatch? {
        guard let o, let id = o["id"] as? String, !id.isEmpty else { return nil }
        return RemoteDuelMatch(
            id: id,
            language: (o["language"] as? String) ?? "en",
            mode: (o["mode"] as? String) ?? "ranked_classic",
            timerPolicy: (o["timer_policy"] as? String) ?? "per_turn_30s",
            matchFormat: (o["match_format"] as? String) ?? "escalating",
            topicFilter: (o["topic_filter"] as? String) ?? "",
            player1Id: (o["player1_id"] as? String) ?? "",
            player2Id: o["player2_id"] as? String,
            status: (o["status"] as? String) ?? "waiting",
            currentTurnPlayer: o["current_turn_player"] as? String,
            requiredLetter: (o["required_letter"] as? String) ?? "a",
            turnSeq: (o["turn_seq"] as? Int) ?? 0,
            turnDeadlineEpoch: parseIsoEpoch(o["turn_deadline_at"] as? String),
            p1BankMs: (o["p1_bank_ms"] as? Int) ?? 180_000,
            p2BankMs: (o["p2_bank_ms"] as? Int) ?? 180_000,
            p1Lives: (o["p1_lives"] as? Int) ?? 3,
            p2Lives: (o["p2_lives"] as? Int) ?? 3,
            minWordLength: (o["min_word_length"] as? Int) ?? 2,
            winnerId: o["winner_id"] as? String,
            endReason: o["end_reason"] as? String,
            disputeReason: o["dispute_reason"] as? String,
            p1Reaction: o["p1_reaction"] as? String,
            p2Reaction: o["p2_reaction"] as? String
        )
    }

    private func parseMove(_ o: [String: Any]?) -> RemoteDuelMove? {
        guard let o, let id = o["id"] as? String, !id.isEmpty else { return nil }
        let lemmaId = (o["lemma_entry_id"] as? NSNumber)?.int64Value
        let submitted = (o["submitted_text"] as? String) ?? ""
        return RemoteDuelMove(
            id: id,
            turnSeq: (o["turn_seq"] as? Int) ?? 0,
            playerId: (o["player_id"] as? String) ?? "",
            submittedText: submitted,
            canonicalWord: (o["canonical_word"] as? String) ?? submitted,
            lemmaEntryId: lemmaId,
            nextLetter: (o["next_letter"] as? String) ?? "",
            accepted: (o["accepted"] as? Bool) ?? true
        )
    }

    func duelRegisterToken(installId: String, secretToken: String) async -> Bool {
        let body: [String: Any] = [
            "p_install_id": installId,
            "p_token_hash": Self.sha256RawHex(secretToken),
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_register_token", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return (obj["ok"] as? Bool) ?? false
    }

    func duelMatchmake(
        installId: String,
        secretToken: String,
        action: String,
        language: String = "en",
        timerPolicy: String = "per_turn_30s",
        matchFormat: String = "escalating",
        topicFilter: String = "",
        code: String? = nil
    ) async -> DuelMatchmakeResult {
        _ = await duelRegisterToken(installId: installId, secretToken: secretToken)
        var body: [String: Any] = [
            "p_install_id": installId,
            "p_token": secretToken,
            "p_action": action,
            "p_language": language,
            "p_timer_policy": timerPolicy,
            "p_match_format": matchFormat,
            "p_topic_filter": topicFilter,
        ]
        body["p_code"] = code ?? NSNull()
        guard let data = await post(path: "/rest/v1/rpc/duel_matchmake", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return DuelMatchmakeResult(status: "error", code: "", match: nil, error: "OFFLINE")
        }
        if let err = o["error"] as? String, !err.isEmpty {
            return DuelMatchmakeResult(status: "error", code: "", match: nil, error: err)
        }
        return DuelMatchmakeResult(
            status: (o["status"] as? String) ?? "queued",
            code: (o["code"] as? String) ?? "",
            match: parseMatch(o["match"] as? [String: Any]),
            error: nil
        )
    }

    func duelSubmitMove(
        matchId: String,
        playerId: String,
        secretToken: String,
        expectedTurnSeq: Int,
        submittedText: String,
        normWord: String,
        displayWord: String,
        lemmaEntryId: Int64,
        nextLetter: String,
        idempotencyKey: String
    ) async -> DuelSubmitResult {
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_player_id": playerId,
            "p_token": secretToken,
            "p_expected_turn_seq": expectedTurnSeq,
            "p_submitted_text": submittedText,
            "p_norm_word": normWord,
            "p_display_word": displayWord,
            "p_lemma_entry_id": lemmaEntryId,
            "p_next_letter": nextLetter,
            "p_idempotency_key": idempotencyKey,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_submit_move", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return DuelSubmitResult(outcome: "SERVICE_UNAVAILABLE", move: nil, match: nil)
        }
        return DuelSubmitResult(
            outcome: (o["outcome"] as? String) ?? "SERVICE_UNAVAILABLE",
            move: parseMove(o["move"] as? [String: Any]),
            match: parseMatch(o["match"] as? [String: Any])
        )
    }

    func duelPeerDispute(matchId: String, reporterId: String, secretToken: String, turnSeq: Int, reason: String) async -> RemoteDuelMatch? {
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_reporter_id": reporterId,
            "p_token": secretToken,
            "p_turn_seq": turnSeq,
            "p_reason": reason,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_peer_dispute", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelFinishOrClaim(matchId: String, actorId: String, secretToken: String, action: String) async -> RemoteDuelMatch? {
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_actor_id": actorId,
            "p_token": secretToken,
            "p_action": action,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_finish_or_claim", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelSendReaction(matchId: String, actorId: String, secretToken: String, reaction: String) async -> Bool {
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_actor_id": actorId,
            "p_token": secretToken,
            "p_reaction": reaction,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_send_reaction", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (o["ok"] as? Bool) ?? false
    }

    func duelRematch(prevMatchId: String, actorId: String, secretToken: String) async -> RemoteDuelMatch? {
        let body: [String: Any] = [
            "p_prev_match_id": prevMatchId,
            "p_actor_id": actorId,
            "p_token": secretToken,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_rematch", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelBlockOrReport(actorId: String, secretToken: String, targetId: String, action: String, matchId: String? = nil, reason: String = "") async -> Bool {
        var body: [String: Any] = [
            "p_actor_id": actorId,
            "p_token": secretToken,
            "p_target_id": targetId,
            "p_action": action,
            "p_reason": reason,
        ]
        body["p_match_id"] = matchId ?? NSNull()
        guard let data = await post(path: "/rest/v1/rpc/duel_block_or_report", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (o["ok"] as? Bool) ?? false
    }

    func duelSetLeagueOptOut(installId: String, secretToken: String, language: String, optOut: Bool) async -> Bool {
        _ = await duelRegisterToken(installId: installId, secretToken: secretToken)
        let body: [String: Any] = [
            "p_install_id": installId,
            "p_token": secretToken,
            "p_language": language,
            "p_opt_out": optOut,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_set_league_opt_out", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (o["ok"] as? Bool) ?? false
    }

    func duelGetLeagueCohort(installId: String, language: String) async -> DuelLeagueCohort? {
        let body: [String: Any] = ["p_install_id": installId, "p_language": language]
        guard let data = await post(path: "/rest/v1/rpc/duel_get_league_cohort", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let arr = o["cohort"] as? [[String: Any]] ?? []
        let entries = arr.map { item in
            DuelLeagueEntry(
                aliasTag: (item["alias_tag"] as? String) ?? "------",
                isMe: (item["is_me"] as? Bool) ?? false,
                rating: (item["rating"] as? Double) ?? 1500.0,
                matchesPlayed: (item["matches_played"] as? Int) ?? 0,
                wins: (item["wins"] as? Int) ?? 0,
                division: (item["division"] as? String) ?? "bronze"
            )
        }
        return DuelLeagueCohort(
            seasonId: (o["season_id"] as? String) ?? "",
            myRating: (o["my_rating"] as? Double) ?? 1500.0,
            myDivision: (o["my_division"] as? String) ?? "bronze",
            myMatches: (o["my_matches"] as? Int) ?? 0,
            myWins: (o["my_wins"] as? Int) ?? 0,
            leagueOptOut: (o["league_opt_out"] as? Bool) ?? false,
            cohort: entries
        )
    }

    func duelGetActiveMatches(installId: String, secretToken: String) async -> [RemoteDuelMatch] {
        _ = await duelRegisterToken(installId: installId, secretToken: secretToken)
        let body: [String: Any] = ["p_install_id": installId, "p_token": secretToken]
        guard let data = await post(path: "/rest/v1/rpc/duel_get_active_matches", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = o["matches"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parseMatch($0) }
    }

    func duelFetchMatchAndMoves(matchId: String) async -> (RemoteDuelMatch?, [RemoteDuelMove]) {
        async let mData = get(path: "/rest/v1/duel_matches?id=eq.\(matchId)&select=*")
        async let mvData = get(path: "/rest/v1/duel_moves?match_id=eq.\(matchId)&accepted=eq.true&order=turn_seq.asc&select=*")
        let matchArr = (await mData).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
        let moveArr = (await mvData).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        return (parseMatch(matchArr?.first), moveArr.compactMap { parseMove($0) })
    }

    private func get(path: String) async -> Data? {
        guard let url = URL(string: Self.supabaseURL + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "GET"
        req.setValue(Self.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(Self.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }

    private func post(path: String, body: [String: Any]) async -> Data? {
        guard let url = URL(string: Self.supabaseURL + path),
              let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(Self.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }
}
