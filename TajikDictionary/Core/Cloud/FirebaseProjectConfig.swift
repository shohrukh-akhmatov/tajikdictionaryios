import Foundation

/// Typed reader for bundled `GoogleService-Info.plist` (`zabonomuz`, `europe-west1`).
struct FirebaseProjectConfig: Sendable, Equatable {
    static let approvedProjectID = "zabonomuz"
    static let approvedBundleID = "tj.tajikdictionary"
    static let approvedRegion = "europe-west1"
    static let approvedCallableOrigin = "https://\(approvedRegion)-\(approvedProjectID).cloudfunctions.net"
    static let approvedRTDBHost = "zabonomuz-default-rtdb.europe-west1.firebasedatabase.app"

    static func approvedRTDBOrigin(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.query == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let host = components.host?.lowercased(),
              host == approvedRTDBHost else {
            return nil
        }
        return URL(string: "https://\(host)")
    }

    static func approvedRTDBLiveChildURL(base: String, matchId: String, child: String, idToken: String) -> URL? {
        guard let origin = approvedRTDBOrigin(base),
              ["h", "last", "rematch"].contains(child),
              !matchId.isEmpty, matchId.utf8.count <= 128,
              matchId.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 || $0 == 58 || $0 == 45 }),
              !idToken.isEmpty else {
            return nil
        }
        var parts = URLComponents(url: origin.appendingPathComponent("live/\(matchId)/\(child).json"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [URLQueryItem(name: "auth", value: idToken)]
        return parts?.url
    }

    var matchesApprovedProject: Bool {
        projectId == Self.approvedProjectID && bundleId == Self.approvedBundleID
            && !apiKey.isEmpty && !googleAppId.isEmpty
    }

    // A remote flag may enable this one immutable origin, not choose where
    // a credential is sent. No userinfo, ports, redirects, query or path.
    static func approvedCallableBase(_ base: String) -> Bool {
        base == approvedCallableOrigin || base == approvedCallableOrigin + "/"
    }

    static func approvedCallableURL(base: String, name: String) -> URL? {
        guard approvedCallableBase(base), !name.isEmpty, name.utf8.count <= 64,
              name.utf8.first.map({ (65...90).contains($0) || (97...122).contains($0) }) == true,
              name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) })
        else { return nil }
        return URL(string: approvedCallableOrigin + "/" + name)
    }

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
        guard !apiKey.isEmpty, !googleAppId.isEmpty, projectId == approvedProjectID,
              bundleId == approvedBundleID else {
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

/// Revocable exact config visit shared with the asynchronous HTTP dispatch.
/// The actor rotates it whenever config changes or freshness expires.
final class FirebaseConfigPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var retired = false
    private let expiresAt: TimeInterval
    private let issuedAt: TimeInterval

    init(expiresAt: TimeInterval, issuedAt: TimeInterval = Date().timeIntervalSince1970) {
        self.expiresAt = expiresAt
        self.issuedAt = issuedAt
    }

    func revoke() {
        lock.lock()
        retired = true
        lock.unlock()
    }

    func admits(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !retired && now.isFinite && issuedAt.isFinite && expiresAt.isFinite &&
            now >= issuedAt && now < expiresAt
    }
}

/// An explicit receipt from a future trusted, mounted adult/account provider.
/// Its generation must be retired on any owner, account, consent or project change.
/// Merely finding a UID in legacy UserDefaults is not this authority.
struct FirebaseCallableAdmission: Sendable {
    struct Binding: Sendable, Equatable {
        let projectID: String
        let uid: String
        let generation: UUID
    }

    let binding: Binding
    // These are supplied by an authorized secure credential provider only.
    // No legacy defaults reading/writing or migration is performed here.
    let refreshToken: String
    let isCurrent: @Sendable () -> Bool
    // Must atomically compare the current generation and save the secure
    // credential. False means no confirmed write, never authorization to sign up.
    let persistRefreshToken: @Sendable (String) -> Bool
    var ownerEpoch: String? = nil
    var appCheckToken: (@Sendable () -> String?)? = nil

    var isAdmitted: Bool {
        binding.projectID == FirebaseProjectConfig.approvedProjectID
            && Self.validUID(binding.uid) && Self.validRefreshToken(refreshToken) && isCurrent()
    }

    /// Read the current synchronous cache only after the latest exact owner
    /// admission. Recheck after token access; it may itself retire the owner.
    func currentAppCheckForDispatch() -> String? {
        guard isAdmitted, let token = appCheckToken?(),
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isAdmitted else { return nil }
        return token
    }

    /// The header selected for this request must still be the current
    /// cache value when the transport actually sends (and returns).
    func sameAppCheckForDispatch(_ selected: String) -> Bool {
        currentAppCheckForDispatch().map { $0.utf8.elementsEqual(selected.utf8) } == true
    }

    static func validUID(_ uid: String) -> Bool {
        !uid.isEmpty && uid.utf8.count <= 128 && uid.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validRefreshToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8192 &&
            value.utf8.allSatisfy { $0 > 32 && $0 < 127 }
    }
}

struct FirebaseAuthTokenReceipt: Sendable, Equatable {
    let binding: FirebaseCallableAdmission.Binding
    let idToken: String
    let issuedAt: TimeInterval
    let expiresAt: TimeInterval

    func isFresh(now: TimeInterval) -> Bool {
        now.isFinite && now >= issuedAt && expiresAt > now + 300
    }
}

struct FirebaseRefreshResponse: Sendable {
    let uid: String
    let idToken: String
    let refreshToken: String
    let expiresIn: TimeInterval
}

// Reject HTTP redirects instead of allowing the OS to forward or reissue a
// request with a credential/body to a different origin.
private final class FirebaseNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum FirebaseHTTPTransport {
    private static let session = URLSession(configuration: .ephemeral,
                                            delegate: FirebaseNoRedirectDelegate(), delegateQueue: nil)

    static func callablePayload(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              (200...599).contains(http.statusCode), data.count <= 512 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return data
    }

    static func dataWithStatus(for request: URLRequest,
                               admit: @Sendable () -> Bool = { true }) async -> (data: Data?, statusCode: Int) {
        guard !Task.isCancelled, admit(), let target = request.url else { return (nil, 0) }
        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled, admit(),
              let http = response as? HTTPURLResponse, http.url == target else { return (nil, 0) }
        return (200...299).contains(http.statusCode) ? (data, http.statusCode) : (nil, http.statusCode)
    }

    static func data(for request: URLRequest,
                     admit: @Sendable () -> Bool = { true }) async -> Data? {
        await dataWithStatus(for: request, admit: admit).data
    }
}

/// Refresh only an explicitly admitted, already-known identity. Never silently
/// sign up or rotate to another UID on a transient/unknown refresh failure.
actor FirebaseAuthSession {
    static let shared = FirebaseAuthSession()

    typealias RefreshOperation = @Sendable (FirebaseProjectConfig, FirebaseCallableAdmission) async -> FirebaseRefreshResponse?
    typealias Clock = @Sendable () -> TimeInterval

    private struct Flight: Sendable {
        let id: UUID
        let binding: FirebaseCallableAdmission.Binding
        let task: Task<FirebaseAuthTokenReceipt?, Never>
    }

    private let refresh: RefreshOperation
    private let clock: Clock
    private var cached: FirebaseAuthTokenReceipt?
    private var flight: Flight?

    init(refresh: RefreshOperation? = nil, clock: @escaping Clock = { Date().timeIntervalSince1970 }) {
        self.refresh = refresh ?? { config, admission in
            await Self.refreshKnownIdentity(config: config, admission: admission)
        }
        self.clock = clock
    }

    func validSession(config: FirebaseProjectConfig? = .bundled,
                      admission: FirebaseCallableAdmission?) async -> FirebaseAuthTokenReceipt? {
        guard !Task.isCancelled, let config, config.matchesApprovedProject,
              let admission, admission.isAdmitted,
              admission.binding.projectID == config.projectId else { return nil }

        let binding = admission.binding
        if let cached, cached.binding == binding, cached.isFresh(now: clock()) {
            return cached
        }

        // Actor reentrancy is not a lock across an await. Share one operation
        // for the exact generation; never start a second account operation.
        if let flight {
            guard flight.binding == binding else { return nil }
            return await finish(flight, admission: admission)
        }

        let operation = refresh
        let now = clock
        let task = Task<FirebaseAuthTokenReceipt?, Never> {
            guard !Task.isCancelled, admission.isAdmitted else { return nil }
            guard let reply = await operation(config, admission),
                  !Task.isCancelled, admission.isAdmitted,
                  reply.uid == binding.uid, Self.validIDToken(reply.idToken),
                  FirebaseCallableAdmission.validRefreshToken(reply.refreshToken),
                  reply.expiresIn.isFinite, reply.expiresIn > 300, reply.expiresIn <= 7200
            else { return nil }
            let issued = now()
            let expiration = issued + reply.expiresIn
            guard issued.isFinite, expiration.isFinite else { return nil }
            if reply.refreshToken != admission.refreshToken {
                // The verified provider must durably preserve the replacement
                // for the same generation before a token can become usable.
                guard admission.isCurrent(), admission.persistRefreshToken(reply.refreshToken),
                      admission.isCurrent() else { return nil }
            }
            return FirebaseAuthTokenReceipt(binding: binding, idToken: reply.idToken,
                                           issuedAt: issued, expiresAt: expiration)
        }
        let next = Flight(id: UUID(), binding: binding, task: task)
        flight = next
        return await finish(next, admission: admission)
    }

    private func finish(_ operation: Flight, admission: FirebaseCallableAdmission) async -> FirebaseAuthTokenReceipt? {
        let result = await operation.task.value
        if flight?.id == operation.id {
            flight = nil
            // A failed refresh preserves the provider's identity; no signup,
            // credential deletion, fallback account or false success.
            if let result, admission.isAdmitted, result.binding == admission.binding {
                cached = result
            }
        }
        guard !Task.isCancelled, admission.isAdmitted, let result,
              cached == result, result.binding == admission.binding,
              result.isFresh(now: clock()) else { return nil }
        return result
    }

    private static func validIDToken(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return value.utf8.count <= 8192 && parts.count == 3 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            }
        }
    }

    private static func formEncode(_ value: String) -> String? {
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: safe)
    }

    private static func refreshKnownIdentity(config: FirebaseProjectConfig,
                                             admission: FirebaseCallableAdmission) async -> FirebaseRefreshResponse? {
        guard config.matchesApprovedProject, admission.isAdmitted,
              var parts = URLComponents(string: "https://securetoken.googleapis.com/v1/token"),
              let encoded = formEncode(admission.refreshToken) else { return nil }
        parts.queryItems = [URLQueryItem(name: "key", value: config.apiKey)]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.httpBody = Data("grant_type=refresh_token&refresh_token=\(encoded)".utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(config.bundleId, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.setValue(admission.currentAppCheckForDispatch(), forHTTPHeaderField: "X-Firebase-AppCheck")
        guard let data = await FirebaseHTTPTransport.data(for: request, admit: admission.isCurrent),
              let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uid = response["user_id"] as? String,
              let token = response["id_token"] as? String,
              let nextRefresh = response["refresh_token"] as? String,
              let seconds = response["expires_in"] as? String,
              let expiresIn = Double(seconds) else { return nil }
        return FirebaseRefreshResponse(uid: uid, idToken: token, refreshToken: nextRefresh, expiresIn: expiresIn)
    }

    /// Explicit user-initiated anonymous sign-up via Identity Toolkit REST API.
    /// Never called passively on app launch.
    static func signUpAnonymousExplicit(config: FirebaseProjectConfig? = .bundled, appCheck: String? = nil) async -> FirebaseRefreshResponse? {
        guard let config, config.matchesApprovedProject,
              var parts = URLComponents(string: "https://identitytoolkit.googleapis.com/v1/accounts:signUp") else {
            return nil
        }
        parts.queryItems = [URLQueryItem(name: "key", value: config.apiKey)]
        guard let url = parts.url,
              let body = try? JSONSerialization.data(withJSONObject: ["returnSecureToken": true]) else {
            return nil
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(config.bundleId, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.setValue(appCheck, forHTTPHeaderField: "X-Firebase-AppCheck")
        guard let data = await FirebaseHTTPTransport.data(for: request),
              let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uid = response["localId"] as? String,
              let token = response["idToken"] as? String,
              let refresh = response["refreshToken"] as? String,
              let seconds = response["expiresIn"] as? String,
              let expiresIn = Double(seconds),
              FirebaseCallableAdmission.validUID(uid),
              FirebaseCallableAdmission.validRefreshToken(refresh),
              validIDToken(token),
              expiresIn.isFinite, expiresIn > 300, expiresIn <= 7200 else {
            return nil
        }
        return FirebaseRefreshResponse(uid: uid, idToken: token, refreshToken: refresh, expiresIn: expiresIn)
    }
}
