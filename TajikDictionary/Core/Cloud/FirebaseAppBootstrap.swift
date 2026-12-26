import Foundation
import FirebaseCore
import FirebaseAppCheck
import Security

#if !DEBUG
private final class JahonAppCheckProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        if #available(iOS 14.0, *) {
            return AppAttestProvider(app: app)
        }
        return DeviceCheckProvider(app: app)
    }
}
#endif

/// Configures FirebaseCore + AppCheck at app launch without performing any
/// account creation or network call until an adult learner explicitly starts
/// an online feature.
enum FirebaseAppBootstrap {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var configured = false

    static func configureIfNeeded() {
        lock.withLock {
            guard !configured else { return }
            if FirebaseApp.app() == nil {
                #if DEBUG
                AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
                #else
                AppCheck.setAppCheckProviderFactory(JahonAppCheckProviderFactory())
                #endif
                FirebaseApp.configure()
            }
            configured = true
        }
    }
}

/// Thread-safe cache for the latest Firebase App Check token so synchronous
/// `FirebaseCallableAdmission.appCheckToken` closures can supply it cleanly.
final class FirebaseAppCheckTokenBox: @unchecked Sendable {
    static let shared = FirebaseAppCheckTokenBox()

    private let lock = NSLock()
    private var cachedToken: String?
    private var expiresAt: Date = .distantPast

    private init() {}

    func currentToken() -> String? {
        lock.withLock {
            cachedToken
        }
    }

    private func freshCachedToken(minRemainingSeconds: TimeInterval) -> String? {
        lock.withLock {
            guard let token = cachedToken, !token.isEmpty,
                  expiresAt > Date().addingTimeInterval(minRemainingSeconds) else {
                return nil
            }
            return token
        }
    }

    private func storeToken(_ token: String, expirationDate: Date) {
        lock.withLock {
            cachedToken = token
            expiresAt = expirationDate
        }
    }

    func refreshToken(force: Bool = false) async -> String? {
        FirebaseAppBootstrap.configureIfNeeded()
        if !force, let cached = freshCachedToken(minRemainingSeconds: 120) {
            return cached
        }
        do {
            let result = try await AppCheck.appCheck().token(forcingRefresh: force)
            storeToken(result.token, expirationDate: result.expirationDate)
            return result.token
        } catch {
            return currentToken()
        }
    }

    func clear() {
        lock.withLock {
            cachedToken = nil
            expiresAt = .distantPast
        }
    }
}

private final class SessionGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var profileId: String?
    private var generation = UUID()

    func activate(profileId: String) -> UUID {
        lock.withLock {
            let gen = UUID()
            self.profileId = profileId
            self.generation = gen
            return gen
        }
    }

    func matches(profileId: String, generation: UUID) -> Bool {
        lock.withLock {
            self.profileId == profileId && self.generation == generation
        }
    }

    func clearIfMatches(profileId: String) {
        lock.withLock {
            if self.profileId == profileId {
                self.profileId = nil
                self.generation = UUID()
            }
        }
    }
}

struct StoredFirebaseAccount: Codable, Sendable, Equatable {
    let uid: String
    var refreshToken: String
    var ownerEpoch: String?
    var alias: String?
}

/// Keychain persistence for the explicit adult Firebase anonymous credential.
enum FirebaseKeychainStore {
    private static let service = "tj.tajikdictionary.firebase.auth"

    private static func accountKey(for profileId: String) -> String {
        "jahon.firebase.account.\(profileId)"
    }

    static func load(profileId: String) -> StoredFirebaseAccount? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: profileId),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(StoredFirebaseAccount.self, from: data)
    }

    @discardableResult
    static func save(_ account: StoredFirebaseAccount, profileId: String) -> Bool {
        guard let data = try? JSONEncoder().encode(account) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: profileId),
        ]
        SecItemDelete(baseQuery as CFDictionary)
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    static func delete(profileId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey(for: profileId),
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Coordinates explicit adult consent, Anonymous Auth, App Check token refresh,
/// account registration, and deletion for online duels.
@MainActor
final class FirebaseOnlineIdentityManager {
    static let shared = FirebaseOnlineIdentityManager()

    private let generationBox = SessionGenerationBox()
    private(set) var lastError: String?

    private init() {}

    func consentKey(profileId: String) -> String {
        "online_adult_consent_v1_\(profileId)"
    }

    func hasConfirmedAdultConsent(profileId: String) -> Bool {
        UserDefaults.standard.bool(forKey: consentKey(profileId: profileId))
    }

    func setConfirmedAdultConsent(profileId: String, confirmed: Bool) {
        UserDefaults.standard.set(confirmed, forKey: consentKey(profileId: profileId))
    }

    func hasStoredOnlineAccount(profileId: String) -> Bool {
        FirebaseKeychainStore.load(profileId: profileId) != nil
    }

    func currentUID(profileId: String) -> String? {
        FirebaseKeychainStore.load(profileId: profileId)?.uid
    }

    func currentAlias(profileId: String) -> String? {
        FirebaseKeychainStore.load(profileId: profileId)?.alias
    }

    private func makeAdmission(profileId: String, account: StoredFirebaseAccount, generation: UUID) -> FirebaseCallableAdmission {
        let box = generationBox
        return FirebaseCallableAdmission(
            binding: .init(
                projectID: FirebaseProjectConfig.approvedProjectID,
                uid: account.uid,
                generation: generation
            ),
            refreshToken: account.refreshToken,
            isCurrent: {
                box.matches(profileId: profileId, generation: generation)
            },
            persistRefreshToken: { nextRefresh in
                guard var stored = FirebaseKeychainStore.load(profileId: profileId),
                      stored.uid == account.uid else { return false }
                stored.refreshToken = nextRefresh
                return FirebaseKeychainStore.save(stored, profileId: profileId)
            },
            ownerEpoch: account.ownerEpoch,
            appCheckToken: {
                FirebaseAppCheckTokenBox.shared.currentToken()
            }
        )
    }

    func ensureReadyForOnline(settings: SettingsStore, appLang: String) async -> FirebaseCallableAdmission? {
        lastError = nil
        let profile = settings.activeProfile
        guard !profile.isChild else {
            lastError = "Online duels are available for adults (18+) only."
            return nil
        }
        let profileId = profile.id
        let installId = settings.installId
        guard !installId.isEmpty else {
            lastError = "Device identifier unavailable."
            return nil
        }

        // 1. Ensure fresh remote config with approved Firebase URLs
        _ = await SupabaseSyncClient.shared.fetchRemoteConfigCached()

        // 2. Refresh App Check token
        guard await FirebaseAppCheckTokenBox.shared.refreshToken() != nil else {
            lastError = "App verification failed. Please check your connection and try again."
            return nil
        }

        // 3. Load or create explicit anonymous Firebase credential
        var stored = FirebaseKeychainStore.load(profileId: profileId)
        if stored == nil {
            guard let signup = await FirebaseAuthSession.signUpAnonymousExplicit() else {
                lastError = "Could not connect to online duels right now."
                return nil
            }
            let created = StoredFirebaseAccount(
                uid: signup.uid,
                refreshToken: signup.refreshToken,
                ownerEpoch: nil,
                alias: nil
            )
            guard FirebaseKeychainStore.save(created, profileId: profileId) else {
                lastError = "Could not store your session securely."
                return nil
            }
            stored = created
        }

        guard var account = stored else { return nil }
        let gen = generationBox.activate(profileId: profileId)

        let initialAdmission = makeAdmission(profileId: profileId, account: account, generation: gen)
        await SupabaseSyncClient.shared.mountSession(initialAdmission)

        // 4. Register user account if ownerEpoch is missing
        if account.ownerEpoch == nil || account.ownerEpoch?.isEmpty == true {
            let reg = await SupabaseSyncClient.shared.registerUserAccountWithDetails(
                installId: installId,
                appLang: appLang,
                isChild: false
            )
            guard reg.ok, let epoch = reg.ownerEpoch, !epoch.isEmpty else {
                lastError = "Could not register online duel profile."
                return nil
            }
            account.ownerEpoch = epoch
            account.alias = reg.alias
            FirebaseKeychainStore.save(account, profileId: profileId)
            let updatedAdmission = makeAdmission(profileId: profileId, account: account, generation: gen)
            await SupabaseSyncClient.shared.mountSession(updatedAdmission)
            return updatedAdmission
        }

        return initialAdmission
    }

    func deleteOnlineAccount(settings: SettingsStore) async -> Bool {
        lastError = nil
        let profile = settings.activeProfile
        let profileId = profile.id
        guard !profile.isChild else { return false }
        guard FirebaseKeychainStore.load(profileId: profileId) != nil else {
            setConfirmedAdultConsent(profileId: profileId, confirmed: false)
            return true
        }
        guard await ensureReadyForOnline(settings: settings, appLang: settings.appLanguage.rawValue) != nil else {
            return false
        }
        let ok = await SupabaseSyncClient.shared.requestAccountDeletion(installId: settings.installId)
        if ok {
            FirebaseKeychainStore.delete(profileId: profileId)
            setConfirmedAdultConsent(profileId: profileId, confirmed: false)
            generationBox.clearIfMatches(profileId: profileId)
            await SupabaseSyncClient.shared.unmountSession()
            return true
        }
        lastError = "Could not delete online account right now. Please try again."
        return false
    }
}
