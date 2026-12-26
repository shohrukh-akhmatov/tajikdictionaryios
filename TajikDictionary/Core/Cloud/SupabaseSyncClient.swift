import CryptoKit
import Foundation
import Dispatch
import CoreFoundation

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

struct RemoteEconomyConfig: Sendable, Equatable {
    var duelsBackend: String = "firebase"
    var duelLeaguesEnabled: Bool = false
    var championshipEnabled: Bool = true
    // Historical config field cannot reactivate retired referral rewards.
    var referralsEnabled: Bool { false }
    var cloudSyncEnabled: Bool = false
    var studyBuddyEnabled: Bool = false
    var functionsBaseUrl: String = ""
    var rtdbUrl: String = ""
    var interstitialsEnabled: Bool = false
    var interstitialMaxPerDay: Int = 3
}

struct ChampionshipStatus: Sendable {
    let weekKey: String
    let enrolled: Bool
    let points: Int
    let wins: Int
    let matchesPlayed: Int
    let bestChain: Int
}

/// Current owner policy admits only a fresh, exact Firebase callable route
/// with a trusted mounted account receipt. Missing/unknown/expired config or
/// admission is unavailable, never permission to select a legacy transport.
enum FirebaseCallableRouteAdmission {
    static func allows(backend: String, callableBase: String, configFresh: Bool, trustedAdmission: Bool) -> Bool {
        trustedAdmission && configFresh && backend == "firebase" &&
            FirebaseProjectConfig.approvedCallableBase(callableBase)
    }
}

/// Static config is public but must not accept redirects, cookies, or an
/// unbounded body. This transport is separate from authenticated callables.
private final class RemoteConfigNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum RemoteConfigBodyBudget {
    static let maxBytes = 16 * 1024
    static func admits(statusCode: Int, responseURL: URL?, expectedLength: Int64) -> Bool {
        (200...299).contains(statusCode) &&
            responseURL?.absoluteString.utf8.elementsEqual(SupabaseSyncClient.firebaseRemoteConfigURL.utf8) == true &&
            (expectedLength == -1 || (expectedLength >= 0 && expectedLength <= Int64(maxBytes)))
    }
    static func append(_ byte: UInt8, to data: inout Data) -> Bool {
        guard data.count < maxBytes else { return false }
        data.append(byte)
        return true
    }
}

private enum RemoteConfigTransport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 12
        return URLSession(configuration: config, delegate: RemoteConfigNoRedirectDelegate(), delegateQueue: nil)
    }()

    static func fetch(_ request: URLRequest) async -> Data? {
        guard !Task.isCancelled,
              request.url?.absoluteString.utf8.elementsEqual(SupabaseSyncClient.firebaseRemoteConfigURL.utf8) == true
        else { return nil }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            var completed = false
            defer { if !completed { bytes.task.cancel() } }
            guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                  RemoteConfigBodyBudget.admits(statusCode: http.statusCode, responseURL: http.url,
                                               expectedLength: http.expectedContentLength) else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, RemoteConfigBodyBudget.append(byte, to: &data) else { return nil }
            }
            guard !Task.isCancelled, String(data: data, encoding: .utf8) != nil else { return nil }
            completed = true
            return data
        } catch { return nil }
    }
}

/// Zero-PII HTTP client. Legacy Supabase calls are retired behind `legacySupabaseEnabled`
/// while static configuration is loaded from Firebase Hosting CDN.
actor SupabaseSyncClient {
    static let shared = SupabaseSyncClient()
    static let firebaseRemoteConfigURL = "https://jahon.web.app/config/remote_config.json"
    static let legacySupabaseEnabled = false
    static let supabaseURL = "https://ieefeasxkdnvbjdhqbzz.supabase.co"
    static let supabaseAnonKey =
        "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImllZWZlYXN4a2RudmJqZGhxYnp6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY5MTYyMjQsImV4cCI6MjExMjQ5MjIyNH0.doCiXqjMkItcsPrcyfMNNMrUtXNW6QDsHlfnAAEwL4k"

    private static let remoteConfigCacheKey = "firebase_remote_config_json_v1"
    private static let remoteConfigFetchedAtKey = "firebase_remote_config_fetched_at_v1"
    private static let remoteConfigTTLSeconds: TimeInterval = 24 * 60 * 60

    private var firebaseConfigGeneration = UUID()
    private var firebaseConfigValidUntil: TimeInterval = 0
    private var firebaseConfigPermit = FirebaseConfigPermit(expiresAt: 0)
    typealias RemoteConfigFetch = @Sendable (URLRequest) async -> Data?
    typealias RemoteConfigClock = @Sendable () -> UInt64

    private struct RemoteConfigDownload: Sendable {
        let data: Data?
        let completedAt: TimeInterval
    }
    private struct RemoteConfigFlight {
        let id: UUID
        let task: Task<RemoteConfigDownload, Never>
        var waiters: Set<UUID>
    }

    private let remoteConfigFetch: RemoteConfigFetch
    private let remoteConfigClock: RemoteConfigClock
    private var remoteConfigFlight: RemoteConfigFlight?
    private var lastRemoteConfigFailure: UInt64?

    init(remoteConfigFetch: RemoteConfigFetch? = nil,
         remoteConfigClock: @escaping RemoteConfigClock = { DispatchTime.now().uptimeNanoseconds }) {
        self.remoteConfigFetch = remoteConfigFetch ?? { request in await RemoteConfigTransport.fetch(request) }
        self.remoteConfigClock = remoteConfigClock
    }

    // Deterministic nonsecret waiter count for single-flight regression tests.
    func remoteConfigWaiterCountForTesting() -> Int { remoteConfigFlight?.waiters.count ?? 0 }
    private(set) var cachedConfig = RemoteEconomyConfig() {
        didSet {
            if oldValue != cachedConfig { rotateFirebaseConfigPermit() }
        }
    }

    private func rotateFirebaseConfigPermit() {
        firebaseConfigPermit.revoke()
        firebaseConfigPermit = FirebaseConfigPermit(expiresAt: firebaseConfigValidUntil)
        firebaseConfigGeneration = UUID()
    }

    private func setFirebaseConfigExpiry(_ expiration: TimeInterval) {
        if firebaseConfigValidUntil != expiration {
            firebaseConfigValidUntil = expiration
            rotateFirebaseConfigPermit()
        }
    }
    static let maxIOSSyncBytes = 900_000
    static let maxAndroidSingleProfileSyncBytes = 256_000
    static let syncMinPushIntervalSeconds: TimeInterval = 300
    private static let rateLimitBackoffSeconds: TimeInterval = 10

    nonisolated static func validateClientSyncPushBudget(
        payloadBytes: Int,
        lastPushAt: TimeInterval?,
        now: TimeInterval,
        maxBytes: Int = maxIOSSyncBytes
    ) -> String? {
        guard payloadBytes > 0, payloadBytes <= maxBytes else { return "PAYLOAD_TOO_LARGE" }
        if let lastPushAt, lastPushAt > 0, now >= lastPushAt, now - lastPushAt < syncMinPushIntervalSeconds {
            return "SYNC_COOLDOWN_ACTIVE"
        }
        return nil
    }

    private var mountedAdmission: FirebaseCallableAdmission?
    private var callableCooldownUntil: TimeInterval = 0
    private var lastSyncPushAt: TimeInterval?
    private var cachedSyncCodeHash: String = ""
    private var cachedSyncRevision: Int = 0
    private var cachedSyncContentHash: String = ""

    func mountSession(_ admission: FirebaseCallableAdmission) {
        guard admission.isAdmitted else {
            unmountSession()
            return
        }
        mountedAdmission = admission
    }

    func activeMountedUID() -> String? {
        mountedAdmission?.isAdmitted == true ? mountedAdmission?.binding.uid : nil
    }

    func unmountSession() {
        mountedAdmission = nil
        callableCooldownUntil = 0
    }

    private var registeredDuelTokens: Set<String> = []
    private var lastSyncedBuddySig: String = ""
    private var lastCachedBuddyStatus: StudyBuddyStatus?
    private var lastSyncedSnapshotSig: String = ""
    private var matchMoveCache: [String: [Int: RemoteDuelMove]] = [:]

    private var isLegacySupabaseActive: Bool {
        Self.legacySupabaseEnabled && cachedConfig.duelsBackend == "supabase"
    }

    private var isFirebaseFunctionsActive: Bool {
        cachedConfig.duelsBackend == "firebase" &&
            firebaseConfigPermit.admits() &&
            FirebaseProjectConfig.approvedCallableBase(cachedConfig.functionsBaseUrl)
    }

    // Existing public callsites do not carry a trusted mounted account receipt.
    // Deny before payload construction, caches, hashing or legacy registration.
    // A future provider must explicitly mount or forward its exact receipt.
    private func permitsPrivateCallable(admission: FirebaseCallableAdmission?) -> Bool {
        guard !Task.isCancelled, let resolved = admission, resolved.isAdmitted else { return false }
        return FirebaseCallableRouteAdmission.allows(
            backend: cachedConfig.duelsBackend, callableBase: cachedConfig.functionsBaseUrl,
            configFresh: firebaseConfigPermit.admits(), trustedAdmission: true
        )
    }

    /// Nonsecret counters for deterministic unbound-call regression tests only.
    func privateTransportStateCountForTesting() -> Int {
        registeredDuelTokens.count + (lastSyncedBuddySig.isEmpty ? 0 : 1) +
            (lastCachedBuddyStatus == nil ? 0 : 1) + (lastSyncedSnapshotSig.isEmpty ? 0 : 1) +
            matchMoveCache.count
    }

    static func parseFirebaseRemoteConfig(_ data: Data, base: RemoteEconomyConfig = RemoteEconomyConfig()) -> RemoteEconomyConfig? {
        guard data.count <= RemoteConfigBodyBudget.maxBytes,
              String(data: data, encoding: .utf8) != nil,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var cfg = base
        if let backend = obj["duelsBackend"] as? String, !backend.isEmpty {
            cfg.duelsBackend = backend.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if let leagues = obj["duelLeaguesEnabled"] as? Bool {
            cfg.duelLeaguesEnabled = leagues
        }
        if let championship = obj["championshipEnabled"] as? Bool {
            cfg.championshipEnabled = championship
        }
        if let cloudSync = obj["cloudSyncEnabled"] as? Bool {
            cfg.cloudSyncEnabled = cloudSync
        }
        if let buddy = obj["studyBuddyEnabled"] as? Bool {
            cfg.studyBuddyEnabled = buddy
        }
        if let fnUrl = obj["functionsBaseUrl"] as? String {
            cfg.functionsBaseUrl = fnUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let rtdbUrl = obj["rtdbUrl"] as? String {
            cfg.rtdbUrl = rtdbUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let interstitials = obj["interstitialsEnabled"] as? Bool {
            cfg.interstitialsEnabled = interstitials
        }
        if let maxPerDay = obj["maxInterstitialsPerDay"] as? Int {
            cfg.interstitialMaxPerDay = maxPerDay
        } else if let maxPerDayNum = obj["maxInterstitialsPerDay"] as? NSNumber {
            cfg.interstitialMaxPerDay = maxPerDayNum.intValue
        }
        return cfg
    }

    func fetchRemoteConfigCached(defaults: UserDefaults = .standard) async -> RemoteEconomyConfig {
        guard !Task.isCancelled else { return cachedConfig }
        let waiter = UUID()
        let flight: RemoteConfigFlight
        if var current = remoteConfigFlight {
            current.waiters.insert(waiter)
            remoteConfigFlight = current
            flight = current
        } else {
            let now = Date().timeIntervalSince1970
            if firebaseConfigPermit.admits(now: now) { return cachedConfig }
            let cachedRaw = defaults.string(forKey: Self.remoteConfigCacheKey)
            let fetchedAt = defaults.double(forKey: Self.remoteConfigFetchedAtKey)
            if let cachedRaw, cachedRaw.utf8.count <= RemoteConfigBodyBudget.maxBytes,
               let data = cachedRaw.data(using: .utf8),
               let parsed = Self.parseFirebaseRemoteConfig(data) {
                cachedConfig = parsed
                if fetchedAt.isFinite, now - fetchedAt >= 0, now - fetchedAt < Self.remoteConfigTTLSeconds {
                    setFirebaseConfigExpiry(fetchedAt + Self.remoteConfigTTLSeconds)
                    return cachedConfig
                }
            }
            // Preserve previously approved offline settings but revoke network
            // permission before the cooldown or any actual refresh.
            setFirebaseConfigExpiry(0)
            let tick = remoteConfigClock()
            if let failedAt = lastRemoteConfigFailure,
               tick < failedAt || tick - failedAt < 30_000_000_000 { return cachedConfig }
            guard let url = URL(string: Self.firebaseRemoteConfigURL) else { return cachedConfig }
            var request = URLRequest(url: url, timeoutInterval: 6)
            request.httpMethod = "GET"
            let fetch = remoteConfigFetch
            // One bounded public GET for all concurrent user-triggered callers.
            // It is independent of any learner or credential and is never scheduled.
            let task = Task { [request] in
                let data = await fetch(request)
                return RemoteConfigDownload(data: data, completedAt: Date().timeIntervalSince1970)
            }
            flight = RemoteConfigFlight(id: UUID(), task: task, waiters: [waiter])
            remoteConfigFlight = flight
        }

        let download = await flight.task.value
        guard var current = remoteConfigFlight, current.id == flight.id,
              current.waiters.remove(waiter) != nil else { return cachedConfig }
        if Task.isCancelled {
            // Cancellation of one waiter cannot discard another waiter's valid
            // result. If all are cancelled, retire the attempt without publishing.
            if current.waiters.isEmpty {
                remoteConfigFlight = nil
                lastRemoteConfigFailure = remoteConfigClock()
            } else {
                remoteConfigFlight = current
            }
            return cachedConfig
        }
        remoteConfigFlight = nil
        let now = Date().timeIntervalSince1970
        guard let data = download.data, let parsed = Self.parseFirebaseRemoteConfig(data),
              let raw = String(data: data, encoding: .utf8),
              download.completedAt.isFinite, now >= download.completedAt,
              now - download.completedAt < Self.remoteConfigTTLSeconds else {
            lastRemoteConfigFailure = remoteConfigClock()
            return cachedConfig
        }
        lastRemoteConfigFailure = nil
        cachedConfig = parsed
        setFirebaseConfigExpiry(download.completedAt + Self.remoteConfigTTLSeconds)
        defaults.set(raw, forKey: Self.remoteConfigCacheKey)
        defaults.set(download.completedAt, forKey: Self.remoteConfigFetchedAtKey)
        return cachedConfig
    }

    static func sha256Hex(_ raw: String) -> String {
        let data = Data(raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().utf8)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256RawHex(_ raw: String) -> String {
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func submitContentFeedback(installId: String?, entryId: Int64?, headword: String?, feedbackType: String, payload: [String: Any]) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        if isFirebaseFunctionsActive {
            var fbBody: [String: Any] = ["feedbackType": feedbackType, "payload": payload]
            if let installId { fbBody["installId"] = installId }
            if let entryId { fbBody["entryId"] = entryId }
            if let headword { fbBody["headword"] = headword }
            guard let data = await postFirebaseFunction(name: "submitContentFeedback", body: fbBody),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (obj["ok"] as? Bool) ?? false
        }
        guard isLegacySupabaseActive else { return false }
        var body: [String: Any] = ["p_feedback_type": feedbackType, "p_payload": payload]
        body["p_install_id"] = installId ?? NSNull()
        body["p_entry_id"] = entryId ?? NSNull()
        body["p_headword"] = headword ?? NSNull()
        return await post(path: "/rest/v1/rpc/submit_content_feedback", body: body) != nil
    }

    func pushSyncSnapshot(
        syncCode: String,
        payloadJson: [String: Any],
        consentConfirmed: Bool = true,
        keyGeneration: String = "v1",
        schemaVersion: Int = 1
    ) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        if isFirebaseFunctionsActive {
            let hash = Self.sha256Hex(syncCode)
            guard let rawData = try? JSONSerialization.data(withJSONObject: payloadJson),
                  let serialized = String(data: rawData, encoding: .utf8) else { return false }
            let contentHash = Self.sha256RawHex(serialized)
            let sig = "\(hash)|\(contentHash)"
            if sig == lastSyncedSnapshotSig { return true }
            let now = Date().timeIntervalSince1970
            if Self.validateClientSyncPushBudget(payloadBytes: rawData.count, lastPushAt: lastSyncPushAt, now: now) != nil {
                return false
            }
            guard let epoch = mountedAdmission?.ownerEpoch, !epoch.isEmpty else { return false }
            let expectedRevision = cachedSyncCodeHash == hash ? cachedSyncRevision : 0
            let fbBody: [String: Any] = [
                "syncCodeHash": hash,
                "expectedBindingEpoch": epoch,
                "keyGeneration": keyGeneration,
                "payloadJson": serialized,
                "schemaVersion": schemaVersion,
                "expectedRevision": expectedRevision,
                "operationId": UUID().uuidString,
                "consentConfirmed": consentConfirmed,
            ]
            guard let data = await postFirebaseFunction(name: "pushSyncSnapshot", body: fbBody),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            let status = obj["status"] as? String ?? ""
            let ok = (obj["ok"] as? Bool) == true || status == "saved" || status == "replayed" || status == "unchanged"
            if ok {
                lastSyncedSnapshotSig = sig
                lastSyncPushAt = now
                cachedSyncCodeHash = hash
                cachedSyncRevision = (obj["revision"] as? Int) ?? expectedRevision
                cachedSyncContentHash = (obj["contentHash"] as? String) ?? contentHash
            }
            return ok
        }
        guard isLegacySupabaseActive else { return false }
        let body: [String: Any] = [
            "p_sync_code_hash": Self.sha256Hex(syncCode),
            "p_payload_json": payloadJson,
        ]
        return await post(path: "/rest/v1/rpc/push_sync_snapshot", body: body) != nil
    }

    func pushSyncSnapshot(syncCode: String, payloadData: Data) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        guard let payloadJson = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return false
        }
        return await pushSyncSnapshot(syncCode: syncCode, payloadJson: payloadJson)
    }

    enum PullResult {
        case success(Data)
        case notModified(revision: Int, contentHash: String)
        case notFound
        case unreachable
    }

    func pullSyncSnapshot(syncCode: String, keyGeneration: String = "v1") async -> PullResult {
        guard permitsPrivateCallable(admission: nil) else { return .unreachable }
        if isFirebaseFunctionsActive {
            let hash = Self.sha256Hex(syncCode)
            guard let epoch = mountedAdmission?.ownerEpoch, !epoch.isEmpty else { return .unreachable }
            var fbBody: [String: Any] = [
                "syncCodeHash": hash,
                "expectedBindingEpoch": epoch,
                "keyGeneration": keyGeneration,
            ]
            if cachedSyncCodeHash == hash, cachedSyncRevision > 0, cachedSyncContentHash.count == 64 {
                fbBody["knownRevision"] = cachedSyncRevision
                fbBody["knownContentHash"] = cachedSyncContentHash
            }
            guard let data = await postFirebaseFunction(name: "pullSyncSnapshot", body: fbBody),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .unreachable
            }
            let status = obj["status"] as? String ?? ""
            if status == "not_modified" {
                return .notModified(revision: (obj["revision"] as? Int) ?? cachedSyncRevision,
                                    contentHash: (obj["contentHash"] as? String) ?? cachedSyncContentHash)
            }
            if status == "missing" { return .notFound }
            if status == "found", let payloadStr = obj["payloadJson"] as? String,
               let payloadData = payloadStr.data(using: .utf8) {
                cachedSyncCodeHash = hash
                cachedSyncRevision = (obj["revision"] as? Int) ?? cachedSyncRevision
                cachedSyncContentHash = (obj["contentHash"] as? String) ?? Self.sha256RawHex(payloadStr)
                return .success(payloadData)
            }
            guard (obj["found"] as? Bool) == true,
                  let payload = obj["payload"],
                  let payloadData = try? JSONSerialization.data(withJSONObject: payload) else {
                return .notFound
            }
            return .success(payloadData)
        }
        guard isLegacySupabaseActive else { return .unreachable }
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

    func offlineStudyFeedback(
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
        var feedback = ""
        if targetLang == "en", action == "roleplay" || action == "grammar_write_coach",
           let input = userInput, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let result = await WritingAnalyzer.analyzeAsync(text: input, dueWords: [], targetWords: [])
            feedback = result.issues.isEmpty ? "No common English mistakes found." :
                result.issues.map { issue in
                    let correction = issue.suggestion.isEmpty ? issue.explanation :
                        String(issue.suggestion.dropFirst(issue.suggestion.hasPrefix("Try: ") ? 5 : 0))
                    return "• \(issue.snippet) → \(correction)"
                }.joined(separator: "\n")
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
            grammarRule: grammarRule,
            feedback: feedback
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
        guard permitsPrivateCallable(admission: nil) else { return nil }
        let sig = "\(installId)|\(buddyCode)|\(displayAlias)|\(weeklyActiveDays)|\(weeklyGoalDays)|\(lastActiveDay ?? "")"
        if sig == lastSyncedBuddySig, let cached = lastCachedBuddyStatus {
            return cached
        }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = [
                "buddyCode": buddyCode,
                "displayAlias": displayAlias,
                "weeklyActiveDays": weeklyActiveDays,
                "weeklyGoalDays": weeklyGoalDays,
                "lastActiveDay": lastActiveDay ?? NSNull(),
            ]
            guard let data = await postFirebaseFunction(name: "upsertStudyBuddyProfile", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let status = StudyBuddyStatus(
                buddyCode: (o["buddy_code"] as? String) ?? buddyCode,
                displayAlias: (o["display_alias"] as? String) ?? displayAlias,
                weeklyActiveDays: (o["weekly_active_days"] as? Int) ?? weeklyActiveDays,
                weeklyGoalDays: (o["weekly_goal_days"] as? Int) ?? weeklyGoalDays
            )
            lastSyncedBuddySig = sig
            lastCachedBuddyStatus = status
            return status
        }
        guard isLegacySupabaseActive else { return nil }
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
        guard permitsPrivateCallable(admission: nil) else { return nil }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = ["partnerBuddyCode": partnerBuddyCode]
            guard let data = await postFirebaseFunction(name: "linkStudyBuddy", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return StudyBuddyStatus(
                buddyCode: partnerBuddyCode,
                partnerInstallId: "",
                partnerCode: (o["partner_code"] as? String) ?? "",
                partnerAlias: (o["partner_alias"] as? String) ?? "Buddy",
                partnerActiveDays: (o["partner_active_days"] as? Int) ?? 0,
                partnerGoalDays: (o["partner_goal_days"] as? Int) ?? 3,
                lastNudgeNote: (o["last_nudge_note"] as? String) ?? "",
                canNudgeToday: (o["can_nudge_today"] as? Bool) ?? true
            )
        }
        guard isLegacySupabaseActive else { return nil }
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
        guard permitsPrivateCallable(admission: nil) else { return false }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = ["partnerBuddyCode": toInstallId, "note": note]
            guard let data = await postFirebaseFunction(name: "sendBuddyNudge", body: fbBody),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (obj["sent"] as? Bool) ?? false
        }
        guard isLegacySupabaseActive else { return false }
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
        guard isLegacySupabaseActive else { return false }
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
        grammarRule: String? = nil,
        feedback: String = ""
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
            text = "Draft (\(words) words) received for \(headword) (\(learnerLevel)).\n\(feedback)\(checklist)\(ruleLine)\(modelLine)"
        } else if action == "roleplay" {
            let promptLine = targetLang == "ru" ? "Здравствуйте! Как я могу вам помочь?" : "Hello! How can I help you today?"
            let review = feedback.isEmpty ? "" : feedback + "\n\n"
            text = "\(review)✍️ WRITTEN ROLE-PLAY — \(scenario.uppercased())\nPartner: \"\(promptLine)\"\n💡 Try answering with 1 short written sentence using \"\(headword)\"."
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
                : (action == "grammar_write_coach" ? "Offline writing coach" : "Offline dictionary"),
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
        var generation: String = ""
        var revision: Int = 0
        var lexiconVersion: String = ""
        var champWeek: String? = nil

        var hasValidChessBanks: Bool {
            guard let policy = DuelChessClockPolicy(rawValue: timerPolicy),
                  (0...policy.bankMs).contains(p1BankMs), (0...policy.bankMs).contains(p2BankMs),
                  ["waiting", "active", "finished", "voided"].contains(status),
                  turnDeadlineEpoch.map({ $0.isFinite && $0 >= 0 && $0 <= 9_007_199_254_740.991 }) ?? true
            else { return false }
            if status == "waiting" {
                return p1BankMs == policy.bankMs && p2BankMs == policy.bankMs && endReason == nil && winnerId == nil
            }
            if status == "active" {
                return p1BankMs > 0 && p2BankMs > 0 && endReason == nil && winnerId == nil && currentTurnPlayer != nil &&
                    (currentTurnPlayer == player1Id || currentTurnPlayer == player2Id) &&
                    (turnDeadlineEpoch.map { $0.isFinite && $0 > 0 } ?? false)
            }
            if endReason == "timeout" {
                guard status == "finished", let active = currentTurnPlayer, let opponent = player2Id,
                      active == player1Id || active == opponent,
                      turnDeadlineEpoch.map({ $0 > 0 }) == true else { return false }
                if active == player1Id {
                    return p1BankMs == 0 && p2BankMs > 0 && winnerId == opponent
                }
                return p2BankMs == 0 && p1BankMs > 0 && winnerId == player1Id
            }
            // A zero bank always ends as timeout. Resignation and other
            // terminal states cannot disguise an already expired clock.
            return p1BankMs > 0 && p2BankMs > 0
        }

        /// Display only. The server remains the authority for expiry; local
        /// wall time cannot grow the active bank or change the inactive bank.
        func chessRemainingMs(nowEpoch: TimeInterval) -> (p1: Int, p2: Int) {
            guard hasValidChessBanks, status == "active", nowEpoch.isFinite,
                  let deadline = turnDeadlineEpoch else { return (p1BankMs, p2BankMs) }
            func residual(_ bank: Int) -> Int {
                Int(min(Double(bank), max(0, ceil((deadline - nowEpoch) * 1000))))
            }
            if currentTurnPlayer == player1Id { return (residual(p1BankMs), p2BankMs) }
            if currentTurnPlayer == player2Id { return (p1BankMs, residual(p2BankMs)) }
            return (p1BankMs, p2BankMs)
        }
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

    /// Explicit word-protocol signals (including JSON null) must never
    /// reach a legacy move parser or a success/cache side effect.
    nonisolated static func allowsLegacyDuelRow(_ row: [String: Any]) -> Bool {
        row["wp"] == nil && row["wordProtocol"] == nil && row["word"] == nil
    }

    nonisolated static func allowsLegacyDuelEnvelope(_ envelope: [String: Any]) -> Bool {
        guard allowsLegacyDuelRow(envelope) else { return false }
        for key in ["header", "match", "last", "move"] {
            if let row = envelope[key] as? [String: Any], !allowsLegacyDuelRow(row) { return false }
        }
        return true
    }

    nonisolated static func parseMatchDict(_ o: [String: Any]?, fallbackId: String = "") -> RemoteDuelMatch? {
        // Do not silently downgrade explicitly versioned rooms to the legacy ID wire.
        // Word V2 admission/projector remains unmounted until verified negotiation.
        guard let o, allowsLegacyDuelRow(o) else { return nil }
        let rawId = (o["id"] as? String) ?? (o["matchId"] as? String) ?? fallbackId
        let id = rawId.isEmpty ? fallbackId : rawId
        guard !id.isEmpty else { return nil }

        let policy = (o["tp"] as? String) ?? (o["timer_policy"] as? String) ?? "per_turn_45s"
        let status = (o["st"] as? String) ?? (o["status"] as? String) ?? "waiting"
        let chessPolicy = DuelChessClockPolicy(rawValue: policy)
        let chess = chessPolicy != nil
        func exactInteger(_ value: Any?, maximum: Int64) -> Int64? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let raw = n.doubleValue
            guard raw.isFinite, raw >= 0, raw <= Double(maximum),
                  raw.rounded(.towardZero) == raw else { return nil }
            return Int64(raw)
        }
        let chessP1 = chessPolicy.flatMap { exactInteger(o["b1"], maximum: Int64($0.bankMs)) }
        let chessP2 = chessPolicy.flatMap { exactInteger(o["b2"], maximum: Int64($0.bankMs)) }
        let chessDeadline = chess ? exactInteger(o["dl"], maximum: 9_007_199_254_740_991) : nil
        if chess {
            guard o["tp"] as? String == policy, chessP1 != nil, chessP2 != nil,
                  o["dl"] == nil || chessDeadline != nil,
                  status != "active" || (chessDeadline ?? 0) > 0 else { return nil }
        }

        let deadlineEpoch: TimeInterval?
        if chess {
            deadlineEpoch = chessDeadline.flatMap { $0 > 0 ? Double($0) / 1000 : nil }
        } else if let dlMs = (o["dl"] as? NSNumber)?.doubleValue, dlMs > 0 {
            deadlineEpoch = dlMs / 1000.0
        } else if let iso = o["turn_deadline_at"] as? String, !iso.isEmpty {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = fmt.date(from: iso) {
                deadlineEpoch = d.timeIntervalSince1970
            } else {
                fmt.formatOptions = [.withInternetDateTime]
                deadlineEpoch = fmt.date(from: iso)?.timeIntervalSince1970
            }
        } else {
            deadlineEpoch = nil
        }

        let match = RemoteDuelMatch(
            id: id,
            language: (o["l"] as? String) ?? (o["language"] as? String) ?? "en",
            mode: (o["mode"] as? String) ?? "ranked_classic",
            timerPolicy: policy,
            matchFormat: (o["f"] as? String) ?? (o["match_format"] as? String) ?? "classic",
            topicFilter: (o["topic_filter"] as? String) ?? "",
            player1Id: (o["p1"] as? String) ?? (o["player1_id"] as? String) ?? "",
            player2Id: (o["p2"] as? String) ?? (o["player2_id"] as? String),
            status: status,
            currentTurnPlayer: (o["turn"] as? String) ?? (o["current_turn_player"] as? String),
            requiredLetter: (o["req"] as? String) ?? (o["required_letter"] as? String) ?? "a",
            turnSeq: (o["seq"] as? Int) ?? (o["turn_seq"] as? Int) ?? 0,
            turnDeadlineEpoch: deadlineEpoch,
            p1BankMs: chess ? Int(chessP1 ?? 0) : ((o["p1_bank_ms"] as? Int) ?? 180_000),
            p2BankMs: chess ? Int(chessP2 ?? 0) : ((o["p2_bank_ms"] as? Int) ?? 180_000),
            p1Lives: (o["l1"] as? Int) ?? (o["p1_lives"] as? Int) ?? 3,
            p2Lives: (o["l2"] as? Int) ?? (o["p2_lives"] as? Int) ?? 3,
            minWordLength: (o["minL"] as? Int) ?? (o["min_word_length"] as? Int) ?? 2,
            winnerId: (o["winner"] as? String) ?? (o["winner_id"] as? String),
            endReason: (o["endReason"] as? String) ?? (o["end_reason"] as? String),
            disputeReason: o["dispute_reason"] as? String,
            p1Reaction: (o["rx1"] as? String) ?? (o["p1_reaction"] as? String),
            p2Reaction: (o["rx2"] as? String) ?? (o["p2_reaction"] as? String),
            generation: (o["g"] as? String) ?? (o["generation"] as? String) ?? "",
            revision: (o["r"] as? Int) ?? (o["revision"] as? Int) ?? 0,
            lexiconVersion: (o["lv"] as? String) ?? (o["lexiconVersion"] as? String) ?? "",
            champWeek: o["champWeek"] as? String
        )
        return !chess || match.hasValidChessBanks ? match : nil
    }

    nonisolated static func parseCompactLastMove(match: RemoteDuelMatch, last: [String: Any]?) -> RemoteDuelMove? {
        guard let last, allowsLegacyDuelRow(last),
              let seq = (last["s"] as? NSNumber)?.intValue, seq > 0 else { return nil }
        let lemmaId = (last["i"] as? NSNumber)?.int64Value
        let pSlot = (last["p"] as? NSNumber)?.intValue ?? 1
        let moverId = pSlot == 1 ? match.player1Id : (match.player2Id ?? "")
        let formId = (last["f"] as? String) ?? ""
        let nextLetter = (last["n"] as? String) ?? ""
        return RemoteDuelMove(
            id: "\(match.id):\(seq)",
            turnSeq: seq,
            playerId: moverId,
            submittedText: formId,
            canonicalWord: formId,
            lemmaEntryId: lemmaId,
            nextLetter: nextLetter,
            accepted: true
        )
    }

    private func parseMatch(_ o: [String: Any]?, fallbackId: String = "") -> RemoteDuelMatch? {
        Self.parseMatchDict(o, fallbackId: fallbackId)
    }

    nonisolated static func parseLegacyMoveDict(_ o: [String: Any]?) -> RemoteDuelMove? {
        guard let o, allowsLegacyDuelRow(o), let id = o["id"] as? String, !id.isEmpty else { return nil }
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

    private func ensureDuelTokenRegistered(installId: String, secretToken: String) async -> Bool {
        guard isLegacySupabaseActive else { return false }
        let key = "\(installId)|\(Self.sha256RawHex(secretToken))"
        if registeredDuelTokens.contains(key) { return true }
        let ok = await duelRegisterToken(installId: installId, secretToken: secretToken)
        if ok { registeredDuelTokens.insert(key) }
        return ok
    }

    func duelRegisterToken(installId: String, secretToken: String) async -> Bool {
        guard isLegacySupabaseActive else { return false }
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
        timerPolicy: String = "chess_30s",
        matchFormat: String = "escalating",
        topicFilter: String = "",
        code: String? = nil,
        championship: Bool = false,
        opId: String = UUID().uuidString,
        ticketGeneration: String? = nil,
        reservationId: String? = nil
    ) async -> DuelMatchmakeResult {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return DuelMatchmakeResult(status: "error", code: "", match: nil, error: "OFFLINE") }
        if isFirebaseFunctionsActive {
            var fbBody: [String: Any] = [
                "action": action,
                "installId": installId,
                "opId": opId,
                "language": language,
                "timerPolicy": timerPolicy,
                "matchFormat": matchFormat,
                "championship": championship,
            ]
            if let ticketGeneration { fbBody["ticketGeneration"] = ticketGeneration }
            if let reservationId { fbBody["reservationId"] = reservationId }
            if let code { fbBody["code"] = code }
            guard let data = await postFirebaseFunction(name: "duelMatchmake", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else {
                return DuelMatchmakeResult(status: "error", code: "", match: nil, error: "OFFLINE")
            }
            if let err = o["error"] as? String, !err.isEmpty {
                return DuelMatchmakeResult(status: "error", code: "", match: nil, error: err)
            }
            return DuelMatchmakeResult(
                status: (o["status"] as? String) ?? "queued",
                code: (o["code"] as? String) ?? "",
                match: parseMatch((o["match"] ?? o["header"]) as? [String: Any], fallbackId: (o["matchId"] as? String) ?? ""),
                error: nil
            )
        }
        guard isLegacySupabaseActive else { return DuelMatchmakeResult(status: "error", code: "", match: nil, error: "OFFLINE") }
        guard await ensureDuelTokenRegistered(installId: installId, secretToken: secretToken) else {
            return DuelMatchmakeResult(status: "error", code: "", match: nil, error: "OFFLINE")
        }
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
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else {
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
        idempotencyKey: String,
        language: String = "en",
        formId: String? = nil,
        generation: String? = nil,
        lexiconVersion: String = "2026.12.14"
    ) async -> DuelSubmitResult {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return DuelSubmitResult(outcome: "SERVICE_UNAVAILABLE", move: nil, match: nil) }
        if isFirebaseFunctionsActive {
            // §30.18.2 ID-only wire: send opaque formId + lemmaEntryId + opId; never send raw word text!
            let wireFormId = (formId?.isEmpty == false) ? formId! : "\(language):w:\(lemmaEntryId)"
            let fbBody: [String: Any] = [
                "matchId": matchId,
                "generation": generation ?? matchId,
                "lexiconVersion": lexiconVersion,
                "expectedTurnSeq": expectedTurnSeq,
                "opId": idempotencyKey,
                "formId": wireFormId,
                "lemmaEntryId": lemmaEntryId,
            ]
            guard let data = await postFirebaseFunction(name: "duelSubmitMove", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else {
                return DuelSubmitResult(outcome: "SERVICE_UNAVAILABLE", move: nil, match: nil)
            }
            let updated = parseMatch((o["header"] ?? o["match"]) as? [String: Any], fallbackId: matchId)
            var move: RemoteDuelMove?
            if let updated {
                let mv = RemoteDuelMove(
                    id: "\(matchId):\(expectedTurnSeq + 1)",
                    turnSeq: expectedTurnSeq + 1,
                    playerId: playerId,
                    submittedText: normWord,
                    canonicalWord: displayWord,
                    lemmaEntryId: lemmaEntryId,
                    nextLetter: updated.requiredLetter,
                    accepted: true
                )
                var dict = matchMoveCache[matchId] ?? [:]
                dict[mv.turnSeq] = mv
                matchMoveCache[matchId] = dict
                move = mv
            }
            return DuelSubmitResult(
                outcome: (o["outcome"] as? String) ?? "SERVICE_UNAVAILABLE",
                move: move,
                match: updated
            )
        }
        guard isLegacySupabaseActive else { return DuelSubmitResult(outcome: "SERVICE_UNAVAILABLE", move: nil, match: nil) }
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
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else {
            return DuelSubmitResult(outcome: "SERVICE_UNAVAILABLE", move: nil, match: nil)
        }
        return DuelSubmitResult(
            outcome: (o["outcome"] as? String) ?? "SERVICE_UNAVAILABLE",
            move: Self.parseLegacyMoveDict(o["move"] as? [String: Any]),
            match: parseMatch(o["match"] as? [String: Any])
        )
    }

    func duelPeerDispute(matchId: String, reporterId: String, secretToken: String, turnSeq: Int, reason: String) async -> RemoteDuelMatch? {
        guard permitsPrivateCallable(admission: nil) else { return nil }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = [
                "matchId": matchId,
                "turnSeq": turnSeq,
                "reason": "invalid_lexicon_entry",
            ]
            _ = await postFirebaseFunction(name: "duelReportContent", body: fbBody)
            return nil
        }
        guard isLegacySupabaseActive else { return nil }
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_reporter_id": reporterId,
            "p_token": secretToken,
            "p_turn_seq": turnSeq,
            "p_reason": reason,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_peer_dispute", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelFinishOrClaim(
        matchId: String,
        actorId: String,
        secretToken: String,
        action: String,
        generation: String? = nil,
        expectedTurnSeq: Int = 0,
        opId: String = UUID().uuidString
    ) async -> RemoteDuelMatch? {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return nil }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = [
                "matchId": matchId,
                "generation": generation ?? matchId,
                "expectedTurnSeq": expectedTurnSeq,
                "opId": opId,
                "action": action,
            ]
            guard let data = await postFirebaseFunction(name: "duelFinishOrClaim", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else { return nil }
            let parsed = parseMatch((o["header"] ?? o["match"]) as? [String: Any], fallbackId: matchId)
            if parsed?.status == "finished" || parsed?.status == "voided" || (o["roomDeleted"] as? Bool) == true {
                matchMoveCache.removeValue(forKey: matchId)
            }
            return parsed
        }
        guard isLegacySupabaseActive else { return nil }
        let body: [String: Any] = [
            "p_match_id": matchId,
            "p_actor_id": actorId,
            "p_token": secretToken,
            "p_action": action,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_finish_or_claim", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelSendReaction(
        matchId: String,
        actorId: String,
        secretToken: String,
        reaction: String,
        generation: String? = nil,
        expectedRevision: Int = 1
    ) async -> Bool {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return false }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = [
                "matchId": matchId,
                "generation": generation ?? matchId,
                "expectedRevision": expectedRevision,
                "reaction": reaction,
            ]
            guard let data = await postFirebaseFunction(name: "duelSendReaction", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (o["ok"] as? Bool) ?? false
        }
        guard isLegacySupabaseActive else { return false }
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

    func duelRematchPropose(prevMatchId: String) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        guard let data = await postFirebaseFunction(name: "duelRematchPropose", body: ["matchId": prevMatchId]),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (o["ok"] as? Bool) ?? false
    }

    func duelRematchAccept(prevMatchId: String, language: String = "en", timerPolicy: String = "chess_30s") async -> RemoteDuelMatch? {
        guard permitsPrivateCallable(admission: nil) else { return nil }
        let fbBody: [String: Any] = ["matchId": prevMatchId, "language": language, "timerPolicy": timerPolicy]
        guard let data = await postFirebaseFunction(name: "duelRematchAccept", body: fbBody),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else { return nil }
        return parseMatch(o["header"] as? [String: Any], fallbackId: (o["matchId"] as? String) ?? "")
    }

    func duelRematch(prevMatchId: String, actorId: String, secretToken: String) async -> RemoteDuelMatch? {
        guard permitsPrivateCallable(admission: nil) else { return nil }
        if isFirebaseFunctionsActive {
            // §2.4 & §43.1: Consent-based 2-step rematch — never start a unilateral ticking clock!
            if let accepted = await duelRematchAccept(prevMatchId: prevMatchId) {
                return accepted
            }
            _ = await duelRematchPropose(prevMatchId: prevMatchId)
            return nil
        }
        guard isLegacySupabaseActive else { return nil }
        let body: [String: Any] = [
            "p_prev_match_id": prevMatchId,
            "p_actor_id": actorId,
            "p_token": secretToken,
        ]
        guard let data = await post(path: "/rest/v1/rpc/duel_rematch", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o) else { return nil }
        return parseMatch(o["match"] as? [String: Any])
    }

    func duelBlockOrReport(actorId: String, secretToken: String, targetId: String, action: String, matchId: String? = nil, reason: String = "") async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        if isFirebaseFunctionsActive {
            var fbBody: [String: Any] = ["targetUid": targetId, "action": action, "reason": reason]
            fbBody["matchId"] = matchId ?? NSNull()
            guard let data = await postFirebaseFunction(name: "duelBlockOrReport", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (o["ok"] as? Bool) ?? false
        }
        guard isLegacySupabaseActive else { return false }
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
        guard permitsPrivateCallable(admission: nil) else { return false }
        if isFirebaseFunctionsActive {
            let fbBody: [String: Any] = ["language": language, "optOut": optOut]
            guard let data = await postFirebaseFunction(name: "duelSetLeagueOptOut", body: fbBody),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return (o["ok"] as? Bool) ?? false
        }
        guard isLegacySupabaseActive else { return false }
        guard await ensureDuelTokenRegistered(installId: installId, secretToken: secretToken) else {
            return false
        }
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
        guard permitsPrivateCallable(admission: nil) else { return nil }
        if isFirebaseFunctionsActive {
            guard let data = await postFirebaseFunction(name: "duelGetLeagueCohort", body: ["language": language]),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let arr = o["cohort"] as? [[String: Any]] ?? []
            let entries = arr.map { item in
                DuelLeagueEntry(
                    aliasTag: (item["alias"] as? String) ?? (item["alias_tag"] as? String) ?? "------",
                    isMe: (item["is_me"] as? Bool) ?? false,
                    rating: (item["rating"] as? Double) ?? 1500.0,
                    matchesPlayed: (item["matches"] as? Int) ?? (item["matches_played"] as? Int) ?? 0,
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
        guard isLegacySupabaseActive else { return nil }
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

    func duelFetchActiveMatchesResult(installId: String, secretToken: String) async -> [RemoteDuelMatch]? {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return nil }
        if isFirebaseFunctionsActive {
            guard let data = await postFirebaseFunction(name: "duelGetActiveMatches", body: [:]),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o),
                  let arr = o["matches"] as? [[String: Any]], arr.allSatisfy(Self.allowsLegacyDuelEnvelope) else { return nil }
            return arr.compactMap { item in
                if let header = item["header"] as? [String: Any] {
                    return parseMatch(header, fallbackId: (item["matchId"] as? String) ?? "")
                }
                return parseMatch(item)
            }
        }
        guard isLegacySupabaseActive else { return nil }
        guard await ensureDuelTokenRegistered(installId: installId, secretToken: secretToken) else {
            return nil
        }
        let body: [String: Any] = ["p_install_id": installId, "p_token": secretToken]
        guard let data = await post(path: "/rest/v1/rpc/duel_get_active_matches", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o),
              let arr = o["matches"] as? [[String: Any]] else { return nil }
        return arr.compactMap { parseMatch($0) }
    }

    func duelGetActiveMatches(installId: String, secretToken: String) async -> [RemoteDuelMatch] {
        await duelFetchActiveMatchesResult(installId: installId, secretToken: secretToken) ?? []
    }

    func duelFetchMatchStateEnvelope(matchId: String) async -> (match: RemoteDuelMatch?, lastMove: RemoteDuelMove?, serverGeneration: String?, serverRevision: Int64?, latestRevision: Int64?) {
        guard permitsPrivateCallable(admission: mountedAdmission), isFirebaseFunctionsActive,
              let data = await postFirebaseFunction(name: "duelFetchMatchState", body: ["matchId": matchId]),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o),
              (o["status"] as? String) == "confirmed",
              let rawHeader = o["match"] as? [String: Any],
              let match = parseMatch(rawHeader, fallbackId: matchId) else {
            return (nil, nil, nil, nil, nil)
        }
        let gen = (rawHeader["g"] as? String) ?? matchId
        let rev = (rawHeader["r"] as? NSNumber)?.int64Value
        let rawLast = o["last"] as? [String: Any]
        let lastRev = (rawLast?["r"] as? NSNumber)?.int64Value
        let move = Self.parseCompactLastMove(match: match, last: rawLast)
        if let move {
            var cache = matchMoveCache[matchId] ?? [:]
            cache[move.turnSeq] = move
            matchMoveCache[matchId] = cache
        }
        return (match, move, gen, rev, lastRev)
    }

    func duelRawMatchmakeData(bodyJSON: Data) async -> Data? {
        guard permitsPrivateCallable(admission: mountedAdmission),
              let body = (try? JSONSerialization.jsonObject(with: bodyJSON)) as? [String: Any],
              let data = await postFirebaseFunction(name: "duelMatchmake", body: body) else {
            return nil
        }
        return data
    }

    func duelBlockOrReport(action: String, targetUid: String, matchId: String? = nil, reason: String? = nil) async -> Bool {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return false }
        var body: [String: Any] = ["action": action, "targetUid": targetUid]
        if let matchId { body["matchId"] = matchId }
        if let reason { body["reason"] = reason }
        guard let data = await postFirebaseFunction(name: "duelBlockOrReport", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) ?? false
    }

    func duelFetchMatchAndMoves(matchId: String) async -> (RemoteDuelMatch?, [RemoteDuelMove]) {
        guard permitsPrivateCallable(admission: mountedAdmission) else { return (nil, []) }
        if isFirebaseFunctionsActive {
            guard let data = await postFirebaseFunction(name: "duelFetchMatchState", body: ["matchId": matchId]),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Self.allowsLegacyDuelEnvelope(o),
                  let match = parseMatch(o["match"] as? [String: Any], fallbackId: matchId) else {
                return (nil, [])
            }
            var cache = matchMoveCache[matchId] ?? [:]
            if let lastMove = Self.parseCompactLastMove(match: match, last: o["last"] as? [String: Any]),
               cache[lastMove.turnSeq] == nil {
                cache[lastMove.turnSeq] = lastMove
                matchMoveCache[matchId] = cache
            }
            let moves = cache.values.sorted { $0.turnSeq < $1.turnSeq }
            if match.status == "finished" || match.status == "voided" {
                matchMoveCache.removeValue(forKey: matchId)
            }
            return (match, moves)
        }
        guard isLegacySupabaseActive else { return (nil, []) }
        async let mData = get(path: "/rest/v1/duel_matches?id=eq.\(matchId)&select=*")
        async let mvData = get(path: "/rest/v1/duel_moves?match_id=eq.\(matchId)&accepted=eq.true&order=turn_seq.asc&select=*")
        let matchArr = (await mData).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
        let moveArr = (await mvData).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
        guard (matchArr ?? []).allSatisfy(Self.allowsLegacyDuelRow),
              moveArr.allSatisfy(Self.allowsLegacyDuelRow) else { return (nil, []) }
        return (parseMatch(matchArr?.first), moveArr.compactMap { Self.parseLegacyMoveDict($0) })
    }

    func duelChampionshipEnroll(
        installId: String,
        secretToken: String,
        weekKey: String,
        alias: String,
        language: String = "en"
    ) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        let body: [String: Any] = [
            "installId": installId,
            "weekKey": weekKey,
            "alias": alias,
            "language": language,
        ]
        guard let data = await postFirebaseFunction(name: "duelChampionshipEnroll", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) ?? false
    }

    func duelChampionshipWithdraw(
        installId: String,
        secretToken: String,
        weekKey: String,
        language: String = "en"
    ) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        let body: [String: Any] = [
            "installId": installId,
            "weekKey": weekKey,
            "language": language,
        ]
        guard let data = await postFirebaseFunction(name: "duelChampionshipWithdraw", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) ?? false
    }

    func duelChampionshipStatus(
        installId: String,
        weekKey: String,
        language: String = "en"
    ) async -> ChampionshipStatus? {
        guard permitsPrivateCallable(admission: nil) else { return nil }
        let body: [String: Any] = [
            "installId": installId,
            "weekKey": weekKey,
            "language": language,
        ]
        guard let data = await postFirebaseFunction(name: "duelChampionshipStatus", body: body),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let my = o["myStats"] as? [String: Any]
        return ChampionshipStatus(
            weekKey: (o["weekKey"] as? String) ?? weekKey,
            enrolled: (o["enrolled"] as? Bool) ?? false,
            points: (my?["points"] as? Int) ?? 0,
            wins: (my?["wins"] as? Int) ?? 0,
            matchesPlayed: (my?["matchesPlayed"] as? Int) ?? 0,
            bestChain: (my?["bestChain"] as? Int) ?? 0
        )
    }

    func duelCallForChallenge(
        installId: String,
        secretToken: String,
        targetUid: String,
        language: String = "en",
        timerPolicy: String = "chess_30s"
    ) async -> Bool {
        guard permitsPrivateCallable(admission: nil) else { return false }
        let body: [String: Any] = [
            "installId": installId,
            "targetUid": targetUid,
            "language": language,
            "timerPolicy": timerPolicy,
        ]
        guard let data = await postFirebaseFunction(name: "duelCallForChallenge", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) ?? false
    }

    struct RegistrationResult: Sendable {
        let ok: Bool
        let ownerEpoch: String?
        let alias: String?
        var uid: String? = nil
        var installID: String? = nil

        static func decode(_ data: Data, expectedUID: String, expectedInstall: String) -> Self? {
            guard FirebaseCallableAdmission.validUID(expectedUID), RankedQueueWire.validInstallID(expectedInstall),
                  (1...2048).contains(data.count),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(value.keys).isSubset(of: ["ok", "uid", "installId", "ownerEpoch", "replayed", "alias"]),
                  let ok = value["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
                  let uid = value["uid"] as? String, DuelEventWire.same(uid, expectedUID),
                  let install = value["installId"] as? String, DuelEventWire.same(install, expectedInstall),
                  let epoch = value["ownerEpoch"] as? String, DuelEventWire.canonicalGeneration(epoch),
                  let replayed = value["replayed"] as? NSNumber, CFGetTypeID(replayed) == CFBooleanGetTypeID()
            else { return nil }
            return .init(ok: true, ownerEpoch: epoch, alias: value["alias"] as? String, uid: uid, installID: install)
        }
    }

    func registerUserAccountWithDetails(installId: String, appLang: String = "en", isChild: Bool = false) async -> RegistrationResult {
        let denied = RegistrationResult(ok: false, ownerEpoch: nil, alias: nil)
        guard let captured = mountedAdmission, permitsPrivateCallable(admission: captured) else { return denied }
        let body: [String: Any] = [
            "installId": installId,
            "platform": "ios",
            "appLang": appLang,
            "isChild": isChild,
        ]
        guard let data = await postFirebaseFunction(name: "registerUserAccount", body: body,
            admission: captured, requireOwnerEpoch: false), !Task.isCancelled,
              captured.isAdmitted, mountedAdmission?.binding == captured.binding,
              let confirmed = RegistrationResult.decode(data, expectedUID: captured.binding.uid,
                expectedInstall: installId) else { return denied }
        // The manager owns exact secure persistence and a subsequent admitted
        // mount. This transport never mutates a global epoch after suspension.
        return confirmed
    }

    func registerUserAccount(installId: String, appLang: String = "en", isChild: Bool = false) async -> Bool {
        await registerUserAccountWithDetails(installId: installId, appLang: appLang, isChild: isChild).ok
    }

    struct AccountDeletionPendingReceipt: Equatable, Sendable {
        let operationID: String
        let replayed: Bool
        static func decode(_ data: Data, expectedOperation: String) -> Self? {
            guard DuelEventWire.canonicalGeneration(expectedOperation), (1...2048).contains(data.count),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  Set(value.keys) == ["requestAccepted", "deletionCompleted", "operationId", "status", "replayed"],
                  let accepted = value["requestAccepted"] as? NSNumber, CFGetTypeID(accepted) == CFBooleanGetTypeID(),
                  accepted.boolValue,
                  let completed = value["deletionCompleted"] as? NSNumber, CFGetTypeID(completed) == CFBooleanGetTypeID(),
                  !completed.boolValue, value["status"] as? String == "requested",
                  let operation = value["operationId"] as? String, DuelEventWire.same(operation, expectedOperation),
                  let replayed = value["replayed"] as? NSNumber, CFGetTypeID(replayed) == CFBooleanGetTypeID()
            else { return nil }
            return Self(operationID: operation, replayed: replayed.boolValue)
        }
    }

    // Legacy Bool cannot distinguish a requested deletion from completion.
    // Held instead of silently issuing an unscoped delete or claiming success.
    func requestAccountDeletion(installId: String, operationId: String = UUID().uuidString.lowercased()) async -> Bool {
        false
    }

    func requestExactAccountDeletion(installId: String, operationId: String,
                                     admission: FirebaseCallableAdmission) async -> AccountDeletionPendingReceipt? {
        guard FirebaseOnlinePilotRuntime.hasAtomicDeletionDispatch,
              permitsPrivateCallable(admission: admission),
              let epoch = admission.ownerEpoch, DuelEventWire.canonicalGeneration(epoch),
              RankedQueueWire.validInstallID(installId), DuelEventWire.canonicalGeneration(operationId) else { return nil }
        let body: [String: Any] = [
            "installId": installId, "platform": "ios", "operationId": operationId,
            "expectedOwnerEpoch": epoch, "confirmAccountDeletion": true,
        ]
        guard let data = await postFirebaseFunction(name: "requestAccountDeletion", body: body, admission: admission),
              !Task.isCancelled, admission.isAdmitted else { return nil }
        return AccountDeletionPendingReceipt.decode(data, expectedOperation: operationId)
    }

    func duelPrivateChallenge(operation: String, ownerReceipt: String, command: [String: Any]) async -> [String: Any]? {
        guard permitsPrivateCallable(admission: nil) else { return nil }
        let envelope: [String: Any] = [
            "operation": operation,
            "ownerReceipt": ownerReceipt,
            "command": command,
        ]
        guard let data = await postFirebaseFunction(name: "duelPrivateChallenge", body: envelope),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    func upsertFcmToken(
        token: String,
        platform: String = "ios",
        quietStartHour: Int = 22,
        quietEndHour: Int = 8,
        notificationsOptIn: Bool,
        installId: String = "",
        expectedRevision: Int? = nil,
        operationId: String = UUID().uuidString,
        timeZone: String = TimeZone.current.identifier
    ) async -> Bool {
        guard permitsPrivateCallable(admission: nil), installId.count >= 8 else { return false }
        var body: [String: Any] = [
            "installId": installId,
            "platform": platform,
            "notificationsOptIn": notificationsOptIn,
            "expectedRevision": expectedRevision ?? NSNull(),
            "operationId": operationId,
        ]
        if notificationsOptIn {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 10, trimmed.count <= 4096 else { return false }
            body["token"] = trimmed
            body["osPermissionGranted"] = true
            body["timeZone"] = timeZone
            body["quietStartHour"] = max(0, min(23, quietStartHour))
            body["quietEndHour"] = max(0, min(23, quietEndHour))
        }
        guard let data = await postFirebaseFunction(name: "upsertFcmToken", body: body),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (obj["ok"] as? Bool) ?? false
    }

    // Held until a trusted owner and config receipt spans both requests and publication.
    func fetchRtdbLiveProjection(matchId: String) async -> (RemoteDuelMatch?, RemoteDuelMove?) {
        (nil, nil)
    }

    private func postFirebaseFunction(name: String, body: [String: Any],
                                      admission: FirebaseCallableAdmission? = nil,
                                      requireOwnerEpoch: Bool = true) async -> Data? {
        let now = Date().timeIntervalSince1970
        guard now >= callableCooldownUntil else { return nil }
        guard !Task.isCancelled, let admission = admission ?? mountedAdmission,
              (!requireOwnerEpoch || !(admission.ownerEpoch ?? "").isEmpty),
              admission.currentAppCheckForDispatch() != nil,
              permitsPrivateCallable(admission: admission),
              let url = FirebaseProjectConfig.approvedCallableURL(base: cachedConfig.functionsBaseUrl, name: name),
              let envelope = try? JSONSerialization.data(withJSONObject: ["data": body]) else { return nil }
        let generation = firebaseConfigGeneration
        let permit = firebaseConfigPermit
        let scoped = FirebaseCallableAdmission(
            binding: admission.binding, refreshToken: admission.refreshToken,
            isCurrent: { permit.admits() && admission.isCurrent() },
            persistRefreshToken: { value in
                permit.admits() && admission.isCurrent() && admission.persistRefreshToken(value)
            },
            ownerEpoch: admission.ownerEpoch,
            appCheckToken: admission.appCheckToken
        )
        guard let receipt = await FirebaseAuthSession.shared.validSession(admission: scoped),
              !Task.isCancelled, admission.isAdmitted, receipt.binding == admission.binding,
              generation == firebaseConfigGeneration, isFirebaseFunctionsActive,
              FirebaseProjectConfig.approvedCallableURL(base: cachedConfig.functionsBaseUrl, name: name) == url,
              let appCheck = scoped.currentAppCheckForDispatch()
        else { return nil }
        // Token may have expired or rotated during the awaited ID-token
        // refresh above. Capture only the current synchronous cache here.
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = envelope
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(receipt.idToken)", forHTTPHeaderField: "Authorization")
        req.setValue(appCheck, forHTTPHeaderField: "X-Firebase-AppCheck")
        let (maybeData, statusCode) = await FirebaseHTTPTransport.dataWithStatus(for: req, admit: {
            scoped.sameAppCheckForDispatch(appCheck)
        })
        if statusCode == 429 {
            callableCooldownUntil = Date().timeIntervalSince1970 + Self.rateLimitBackoffSeconds
            return nil
        }
        guard let data = maybeData,
              !Task.isCancelled, admission.isAdmitted,
              generation == firebaseConfigGeneration, isFirebaseFunctionsActive,
              FirebaseProjectConfig.approvedCallableURL(base: cachedConfig.functionsBaseUrl, name: name) == url,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(root.keys) == Set(["result"]),
              let result = root["result"], JSONSerialization.isValidJSONObject(result),
              let unwrapped = try? JSONSerialization.data(withJSONObject: result)
        else { return nil }
        return unwrapped
    }

    private func get(path: String) async -> Data? {
        guard isLegacySupabaseActive,
              let url = URL(string: Self.supabaseURL + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "GET"
        req.setValue(Self.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(Self.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }

    private func post(path: String, body: [String: Any]) async -> Data? {
        guard isLegacySupabaseActive,
              let url = URL(string: Self.supabaseURL + path),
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
