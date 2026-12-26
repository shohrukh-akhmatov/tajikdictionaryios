import Foundation
import FirebaseCore
import FirebaseAppCheck
import Security

private final class JahonAppCheckProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        if #available(iOS 14.0, *) {
            return AppAttestProvider(app: app)
        }
        return DeviceCheckProvider(app: app)
    }
}

/// Configures FirebaseCore + AppCheck only when an explicit token request
/// is admitted. Periodic App Check token refresh stays disabled.
enum FirebaseAppBootstrap {
    private static let lock = NSLock()
    static let tokenAutoRefreshEnabled = false
    nonisolated(unsafe) private static var configured = false

    static func configureIfNeeded() {
        lock.withLock {
            guard !configured else { return }
            if FirebaseApp.app() == nil {
                #if DEBUG
                // Signed phone builds use the same attestation as the release.
                // An explicit development token still selects Firebase's debug provider.
                #if targetEnvironment(simulator)
                let useDebugProvider = true
                #else
                let useDebugProvider = ProcessInfo.processInfo.environment["FIRAAppCheckDebugToken"] != nil
                #endif
                if useDebugProvider {
                    AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
                } else {
                    AppCheck.setAppCheckProviderFactory(JahonAppCheckProviderFactory())
                }
                #else
                AppCheck.setAppCheckProviderFactory(JahonAppCheckProviderFactory())
                #endif
                FirebaseApp.configure()
            }
            // The plist is the first-run default; force the same choice for
            // upgrades with a persisted SDK setting before requesting a token.
            AppCheck.appCheck().isTokenAutoRefreshEnabled = tokenAutoRefreshEnabled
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

    /// Synchronous transport admission has no SDK side effect. Reject stale
    /// credentials, including a token nearing expiry during a request.
    func currentToken() -> String? {
        freshCachedToken(minRemainingSeconds: 60)
    }

    static func usableToken(_ token: String?, expiresAt: Date, now: Date,
                            minRemainingSeconds: TimeInterval = 60) -> String? {
        guard let token, !token.isEmpty, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              now.timeIntervalSinceReferenceDate.isFinite, expiresAt.timeIntervalSinceReferenceDate.isFinite,
              minRemainingSeconds.isFinite, minRemainingSeconds >= 0,
              expiresAt.timeIntervalSince(now) > minRemainingSeconds else { return nil }
        return token
    }

    private func freshCachedToken(minRemainingSeconds: TimeInterval) -> String? {
        lock.withLock {
            Self.usableToken(cachedToken, expiresAt: expiresAt, now: Date(),
                minRemainingSeconds: minRemainingSeconds)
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
            guard let valid = Self.usableToken(result.token, expiresAt: result.expirationDate, now: Date())
            else { return nil }
            storeToken(valid, expirationDate: result.expirationDate)
            return currentToken()
        } catch {
            // Failed refresh cannot resurrect an expired cache. A forced
            // refresh failure also never masquerades as a fresh SDK result.
            return force ? nil : currentToken()
        }
    }

    func clear() {
        lock.withLock {
            cachedToken = nil
            expiresAt = .distantPast
        }
    }
}

/// Process-local owner/visit authority. The same lock serializes retirement
/// and admitted credential mutations; a replacement never resurrects a ticket.
final class AccountDeletionPermit: @unchecked Sendable {
    struct Witness: Sendable {
        fileprivate let permit: AccountDeletionPermit
        fileprivate let generation: UUID

        func withCurrent<T>(_ body: () -> T) -> T? {
            permit.withCurrent(generation, body)
        }

        var isCurrent: Bool { withCurrent { true } == true }
    }

    private let lock = NSLock()
    private var generation = UUID()
    private var active: Bool

    init(active: Bool = true) { self.active = active }

    func capture() -> Witness? {
        lock.withLock {
            guard active else { return nil }
            return Witness(permit: self, generation: generation)
        }
    }

    func owns(_ witness: Witness) -> Bool {
        witness.permit === self && witness.isCurrent
    }

    func retire(active: Bool = true) {
        lock.withLock {
            generation = UUID()
            self.active = active
        }
    }

    private func withCurrent<T>(_ expected: UUID, _ body: () -> T) -> T? {
        lock.withLock {
            guard active, generation == expected else { return nil }
            return body()
        }
    }
}

struct AccountDeletionScope: Sendable {
    let owner: AccountDeletionPermit.Witness
    let visit: AccountDeletionPermit.Witness

    // Fixed owner → visit lock order. A route or owner transition cannot
    // interleave with a credential write admitted by the exact witness.
    func withCurrent<T>(_ body: () -> T) -> T? {
        owner.withCurrent { visit.withCurrent(body) } ?? nil
    }

    var isCurrent: Bool { withCurrent { true } == true }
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

    func withCurrent<T>(profileId: String, generation expected: UUID, _ body: () -> T) -> T? {
        lock.withLock {
            guard self.profileId == profileId, generation == expected else { return nil }
            return body()
        }
    }

    func clearIfMatches(profileId: String, generation expected: UUID? = nil) {
        lock.withLock {
            if self.profileId == profileId && (expected == nil || expected == generation) {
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
    // A durable request reservation, not a deletion completion. Optional for
    // compatibility with previously stored secure accounts.
    var pendingDeletionOperationID: String? = nil
    // Persisted only from an exact registration reply; older accounts without
    // this witness cannot acquire a deletion request by guessing a new install.
    var registeredInstallID: String? = nil

    func permitsDeletion(existingInstallID: String) -> Bool {
        guard let ownerEpoch, DuelEventWire.canonicalGeneration(ownerEpoch),
              let registeredInstallID, DuelEventWire.same(registeredInstallID, existingInstallID),
              RankedQueueWire.validInstallID(existingInstallID),
              FirebaseCallableAdmission.validUID(uid),
              FirebaseCallableAdmission.validRefreshToken(refreshToken) else { return false }
        return pendingDeletionOperationID.map(DuelEventWire.canonicalGeneration) ?? true
    }
}

/// Device-only persistence for explicitly requested Firebase anonymous credentials.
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
        // Never delete a usable credential before its replacement is durable.
        let update = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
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

/// Online Duel runtime is deliberately unbound until a real, independently
/// verified closed-pilot grant/owner-epoch/consent provider can be injected.
/// Neither local preferences, a Firebase UID, an install ID, remote config,
/// nor successful SDK initialization can toggle this gate.
enum FirebaseOnlinePilotRuntime {
    static var hasVerifiedProvider: Bool { false }

    // FirebaseHTTPTransport currently checks an admission Bool and then
    // suspends into URLSession.data(for:). Until task creation/resume is
    // serialized with exact owner/visit/session/config admission, deletion
    // cannot safely cross that launch boundary. Never enable from local state.
    static var hasAtomicDeletionDispatch: Bool { false }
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

    func hasPendingDeletion(profileId: String) -> Bool {
        FirebaseKeychainStore.load(profileId: profileId)?.pendingDeletionOperationID != nil
    }

    func currentUID(profileId: String) -> String? {
        guard let account = FirebaseKeychainStore.load(profileId: profileId),
              account.pendingDeletionOperationID == nil else { return nil }
        return account.uid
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
                guard box.matches(profileId: profileId, generation: generation),
                      let stored = FirebaseKeychainStore.load(profileId: profileId) else { return false }
                return stored.uid == account.uid && stored.ownerEpoch == account.ownerEpoch &&
                    stored.pendingDeletionOperationID == nil
            },
            persistRefreshToken: { nextRefresh in
                box.withCurrent(profileId: profileId, generation: generation) {
                    guard var stored = FirebaseKeychainStore.load(profileId: profileId),
                          stored.uid == account.uid, stored.ownerEpoch == account.ownerEpoch,
                          stored.pendingDeletionOperationID == nil else { return false }
                    stored.refreshToken = nextRefresh
                    return FirebaseKeychainStore.save(stored, profileId: profileId)
                } == true
            },
            ownerEpoch: account.ownerEpoch,
            appCheckToken: {
                FirebaseAppCheckTokenBox.shared.currentToken()
            }
        )
    }

    /// No verified pilot provider is mounted. Never fall through to the
    /// retained legacy anonymous/bootstrap implementation on a local click.
    func ensureReadyForOnline(settings: SettingsStore, appLang: String) async -> FirebaseCallableAdmission? {
        lastError = AppLanguage.localized("Online duels are unavailable right now. Try Practice with Bot!")
        return nil
    }

    // Owner's prior implementation remains available for source review, not
    // as an entry point or authority provider. A verified pilot must replace
    // this flow rather than use local-only consent or self-declared role.
    private func legacyEnsureReadyForOnline(settings: SettingsStore, appLang: String) async -> FirebaseCallableAdmission? {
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

        guard !hasPendingDeletion(profileId: profileId) else {
            lastError = AppLanguage.localized("Online account deletion is pending.")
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

        guard var account = stored, account.pendingDeletionOperationID == nil else { return nil }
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
            guard reg.ok, let epoch = reg.ownerEpoch, DuelEventWire.canonicalGeneration(epoch),
                  let uid = reg.uid, DuelEventWire.same(uid, account.uid),
                  let registeredInstall = reg.installID, DuelEventWire.same(registeredInstall, installId) else {
                lastError = "Could not register online duel profile."
                return nil
            }
            guard generationBox.matches(profileId: profileId, generation: gen),
                  let latest = FirebaseKeychainStore.load(profileId: profileId),
                  latest.uid == account.uid, latest.pendingDeletionOperationID == nil else { return nil }
            account = latest
            account.ownerEpoch = epoch
            account.alias = reg.alias
            account.registeredInstallID = registeredInstall
            guard FirebaseKeychainStore.save(account, profileId: profileId) else { return nil }
            let updatedAdmission = makeAdmission(profileId: profileId, account: account, generation: gen)
            await SupabaseSyncClient.shared.mountSession(updatedAdmission)
            return updatedAdmission
        }

        return initialAdmission
    }

    enum DeletionOutcome { case requested, unconfirmed, unavailable }

    /// Explicit registered-owner request only. Provisional account deletion is
    /// a separate unavailable contract. Never create/register an account to
    /// delete it, mount broad gameplay access, or discard credentials on ACK.
    func deleteOnlineAccount(settings: SettingsStore, scope: AccountDeletionScope) async -> DeletionOutcome {
        lastError = nil
        guard FirebaseOnlinePilotRuntime.hasAtomicDeletionDispatch,
              settings.ownsDeletionOwner(scope.owner), scope.isCurrent else { return .unavailable }
        let profileId = settings.activeProfile.id
        guard let installId = settings.existingInstallIDForDeletion else { return .unavailable }
        let activation = settings.savedWordActivation
        let session = settings.practiceSessionID
        func stillCurrent() -> Bool {
            !Task.isCancelled && scope.isCurrent && settings.ownsDeletionOwner(scope.owner) &&
                settings.activeProfile.id.utf8.elementsEqual(profileId.utf8) &&
                settings.existingInstallIDForDeletion.map { DuelEventWire.same($0, installId) } == true &&
                settings.savedWordActivation == activation && settings.practiceSessionID == session
        }
        guard stillCurrent(), var stored = FirebaseKeychainStore.load(profileId: profileId),
              stored.permitsDeletion(existingInstallID: installId),
              let epoch = stored.ownerEpoch else { return .unavailable }
        let operation = stored.pendingDeletionOperationID ?? UUID().uuidString.lowercased()
        guard DuelEventWire.canonicalGeneration(operation) else { return .unavailable }
        // Revoke earlier gameplay generation before persisting the reservation.
        // A retry always uses the same exact operation, even after process restart.
        let generation = generationBox.activate(profileId: profileId)
        defer { generationBox.clearIfMatches(profileId: profileId, generation: generation) }
        stored.pendingDeletionOperationID = operation
        guard FirebaseKeychainStore.save(stored, profileId: profileId),
              FirebaseKeychainStore.load(profileId: profileId) == stored else { return .unavailable }
        setConfirmedAdultConsent(profileId: profileId, confirmed: false)
        let box = generationBox
        let originalUID = stored.uid
        let currentCredential: @Sendable () -> Bool = {
            scope.withCurrent {
                box.withCurrent(profileId: profileId, generation: generation) {
                    guard let current = FirebaseKeychainStore.load(profileId: profileId) else { return false }
                    return current.uid == originalUID && current.ownerEpoch == epoch &&
                        current.registeredInstallID == installId && current.pendingDeletionOperationID == operation
                } == true
            } == true
        }
        // Do not use ensureReadyForOnline: no new account, registration or
        // global mounted session can be granted by a deletion request.
        _ = await SupabaseSyncClient.shared.fetchRemoteConfigCached()
        guard stillCurrent(), currentCredential(),
              await FirebaseAppCheckTokenBox.shared.refreshToken() != nil,
              stillCurrent(), currentCredential() else { return .unconfirmed }
        let admission = FirebaseCallableAdmission(
            binding: .init(projectID: FirebaseProjectConfig.approvedProjectID, uid: originalUID, generation: generation),
            refreshToken: stored.refreshToken, isCurrent: currentCredential,
            persistRefreshToken: { next in
                scope.withCurrent {
                    box.withCurrent(profileId: profileId, generation: generation) {
                        guard var exact = FirebaseKeychainStore.load(profileId: profileId),
                              exact.uid == originalUID, exact.ownerEpoch == epoch,
                              exact.registeredInstallID == installId, exact.pendingDeletionOperationID == operation else { return false }
                        exact.refreshToken = next
                        return FirebaseKeychainStore.save(exact, profileId: profileId)
                    } == true
                } == true
            }, ownerEpoch: epoch,
            appCheckToken: { FirebaseAppCheckTokenBox.shared.currentToken() })
        let receipt = await SupabaseSyncClient.shared.requestExactAccountDeletion(
            installId: installId, operationId: operation, admission: admission)
        guard stillCurrent(), currentCredential(), receipt?.operationID == operation else { return .unconfirmed }
        // Current backend can acknowledge a durable pending request only.
        // Keep the credential and operation ID for explicit recovery; no local
        // learning data or credential is erased by this response.
        return .requested
    }
}
