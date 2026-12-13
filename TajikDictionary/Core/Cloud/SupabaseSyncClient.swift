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

    func fetchRemoteConfig() async -> RemoteEconomyConfig {
        guard let data = await get(path: "/rest/v1/remote_config?select=key,value_json"),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return cachedConfig
        }
        var cfg = cachedConfig
        for item in arr {
            guard let key = item["key"] as? String,
                  let v = item["value_json"] as? [String: Any] else { continue }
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
        turnIndex: Int = 0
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
            targetLang: targetLang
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
        targetLang: String = "en"
    ) -> AiAssistantResponse {
        let meanings = translations.isEmpty ? "—" : translations.joined(separator: ", ")
        let text: String
        if action == "roleplay" {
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
            label: action == "roleplay" ? "Written Role-Play Coach" : "AI Assistant (Offline Verified)",
            text: text
        )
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
