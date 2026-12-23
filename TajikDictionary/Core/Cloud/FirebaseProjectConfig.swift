import Foundation

/// Typed reader for bundled `GoogleService-Info.plist` (`zabonomuz`, `europe-west1`).
struct FirebaseProjectConfig: Sendable, Equatable {
    let apiKey: String
    let projectId: String
    let googleAppId: String
    let gcmSenderId: String
    let bundleId: String
    let databaseUrl: String
    let storageBucket: String
    let isAnalyticsEnabled: Bool
    let isAdsEnabled: Bool

    static let bundled: FirebaseProjectConfig? = {
        guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return parsePlistData(data)
    }()

    static func parsePlistData(_ data: Data) -> FirebaseProjectConfig? {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = raw as? [String: Any] else {
            return nil
        }
        let apiKey = (dict["API_KEY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let projectId = (dict["PROJECT_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let googleAppId = (dict["GOOGLE_APP_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let gcmSenderId = (dict["GCM_SENDER_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let bundleId = (dict["BUNDLE_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let databaseUrl = (dict["DATABASE_URL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let storageBucket = (dict["STORAGE_BUCKET"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !apiKey.isEmpty, !projectId.isEmpty, !googleAppId.isEmpty else {
            return nil
        }
        return FirebaseProjectConfig(
            apiKey: apiKey,
            projectId: projectId,
            googleAppId: googleAppId,
            gcmSenderId: gcmSenderId,
            bundleId: bundleId,
            databaseUrl: databaseUrl,
            storageBucket: storageBucket,
            isAnalyticsEnabled: (dict["IS_ANALYTICS_ENABLED"] as? Bool) ?? false,
            isAdsEnabled: (dict["IS_ADS_ENABLED"] as? Bool) ?? false
        )
    }
}

/// Lazy, zero-PII Firebase Anonymous Auth token manager.
/// Performs ZERO network requests during offline dictionary/study usage; signs in silently on demand
/// only when an online Firebase Cloud Function is invoked, and persists the single device UID (`one phone = one account`).
actor FirebaseAuthSession {
    static let shared = FirebaseAuthSession()

    private static let uidDefaultsKey = "firebase_anon_uid_v1"
    private static let refreshDefaultsKey = "firebase_anon_refresh_token_v1"

    private var cachedUid: String?
    private var cachedIdToken: String?
    private var tokenExpiresAt: TimeInterval = 0

    func currentUid(defaults: UserDefaults = .standard) -> String? {
        if let cachedUid, !cachedUid.isEmpty { return cachedUid }
        let stored = defaults.string(forKey: Self.uidDefaultsKey)
        if let stored, !stored.isEmpty {
            cachedUid = stored
            return stored
        }
        return nil
    }

    func validIdToken(config: FirebaseProjectConfig? = .bundled, defaults: UserDefaults = .standard) async -> String? {
        guard let config else { return nil }
        let now = Date().timeIntervalSince1970
        if let cachedIdToken, !cachedIdToken.isEmpty, now + 300 < tokenExpiresAt {
            return cachedIdToken
        }
        if let refreshToken = defaults.string(forKey: Self.refreshDefaultsKey), !refreshToken.isEmpty {
            if let refreshed = await refreshIdToken(refreshToken: refreshToken, config: config, defaults: defaults) {
                return refreshed
            }
        }
        return await signInAnonymously(config: config, defaults: defaults)
    }

    private func signInAnonymously(config: FirebaseProjectConfig, defaults: UserDefaults) async -> String? {
        guard let url = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=\(config.apiKey)"),
              let body = try? JSONSerialization.data(withJSONObject: ["returnSecureToken": true]) else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.bundleId.isEmpty {
            req.setValue(config.bundleId, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = obj["idToken"] as? String, !idToken.isEmpty,
              let refreshToken = obj["refreshToken"] as? String, !refreshToken.isEmpty else {
            return nil
        }
        let uid = (obj["localId"] as? String) ?? ""
        let expiresIn = Double((obj["expiresIn"] as? String) ?? "3600") ?? 3600
        cachedUid = uid
        cachedIdToken = idToken
        tokenExpiresAt = Date().timeIntervalSince1970 + expiresIn
        if !uid.isEmpty { defaults.set(uid, forKey: Self.uidDefaultsKey) }
        defaults.set(refreshToken, forKey: Self.refreshDefaultsKey)
        return idToken
    }

    private func refreshIdToken(refreshToken: String, config: FirebaseProjectConfig, defaults: UserDefaults) async -> String? {
        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(config.apiKey)") else {
            return nil
        }
        let encoded = refreshToken.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? refreshToken
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.httpBody = Data("grant_type=refresh_token&refresh_token=\(encoded)".utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if !config.bundleId.isEmpty {
            req.setValue(config.bundleId, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = obj["id_token"] as? String, !idToken.isEmpty else {
            return nil
        }
        let nextRefresh = (obj["refresh_token"] as? String) ?? refreshToken
        let uid = (obj["user_id"] as? String) ?? cachedUid ?? ""
        let expiresIn = Double((obj["expires_in"] as? String) ?? "3600") ?? 3600
        cachedUid = uid
        cachedIdToken = idToken
        tokenExpiresAt = Date().timeIntervalSince1970 + expiresIn
        if !uid.isEmpty { defaults.set(uid, forKey: Self.uidDefaultsKey) }
        defaults.set(nextRefresh, forKey: Self.refreshDefaultsKey)
        return idToken
    }
}
