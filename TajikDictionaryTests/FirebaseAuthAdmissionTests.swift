import Foundation
import XCTest
@testable import TajikDictionary

final class FirebaseAuthAdmissionTests: XCTestCase {
    // Host-app configuration check; never initializes Firebase or requests a token.
    func testAppCheckPeriodicRefreshRemainsDisabled() {
        XCTAssertFalse(FirebaseAppBootstrap.tokenAutoRefreshEnabled)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "FirebaseAppCheckTokenAutoRefreshEnabled") as? Bool, false)
    }

    func testStaticConfigBodyBudgetAndExactResponse() {
        let url = URL(string: SupabaseSyncClient.firebaseRemoteConfigURL)!
        XCTAssertTrue(RemoteConfigBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: -1))
        XCTAssertTrue(RemoteConfigBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: 16384))
        XCTAssertFalse(RemoteConfigBodyBudget.admits(statusCode: 302, responseURL: url, expectedLength: 0))
        XCTAssertFalse(RemoteConfigBodyBudget.admits(statusCode: 200, responseURL: URL(string: url.absoluteString + "?x=1"), expectedLength: 0))
        XCTAssertFalse(RemoteConfigBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: 16385))
        XCTAssertFalse(RemoteConfigBodyBudget.admits(statusCode: 200, responseURL: url, expectedLength: -2))
        var exact = Data(repeating: 97, count: 16383)
        XCTAssertTrue(RemoteConfigBodyBudget.append(97, to: &exact))
        XCTAssertFalse(RemoteConfigBodyBudget.append(97, to: &exact))
        XCTAssertEqual(exact.count, 16384)
        XCTAssertNil(SupabaseSyncClient.parseFirebaseRemoteConfig(Data(repeating: 32, count: 16385)))
        XCTAssertNil(SupabaseSyncClient.parseFirebaseRemoteConfig(Data([0xc3, 0x28])))
    }

    private final class RemoteConfigTestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var tick: UInt64 = 100
        func now() -> UInt64 {
            lock.lock(); defer { lock.unlock() }
            return tick
        }
        func advance(_ amount: UInt64) {
            lock.lock(); defer { lock.unlock() }
            tick += amount
        }
    }

    private actor RemoteConfigHarness {
        private(set) var calls = 0
        private var released = false
        private var result: Data?
        private var pending: [CheckedContinuation<Data?, Never>] = []
        private var observers: [CheckedContinuation<Void, Never>] = []

        func fetch() async -> Data? {
            calls += 1
            if released { return result }
            return await withCheckedContinuation { continuation in
                pending.append(continuation)
                let waiting = observers
                observers.removeAll()
                for observer in waiting { observer.resume() }
            }
        }
        func waitForRequest() async {
            if calls > 0 { return }
            await withCheckedContinuation { observers.append($0) }
        }
        func release(_ value: Data?) {
            released = true
            result = value
            let waiting = pending
            pending.removeAll()
            for continuation in waiting { continuation.resume(returning: value) }
        }
    }

    func testStaticConfigSingleFlightSurvivesOneCancelledWaiter() async {
        let suite = "RemoteConfigSingleFlight-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let harness = RemoteConfigHarness()
        let client = SupabaseSyncClient(remoteConfigFetch: { _ in await harness.fetch() })
        let first = Task { await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!) }
        await harness.waitForRequest()
        let second = Task { await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!) }
        for _ in 0..<1000 {
            if await client.remoteConfigWaiterCountForTesting() == 2 { break }
            await Task.yield()
        }
        let waiterCount = await client.remoteConfigWaiterCountForTesting()
        XCTAssertEqual(waiterCount, 2)
        first.cancel()
        await harness.release(Data(#"{"duelLeaguesEnabled":true}"#.utf8))
        _ = await first.value
        let active = await second.value
        XCTAssertTrue(active.duelLeaguesEnabled)
        let calls = await harness.calls
        XCTAssertEqual(calls, 1)
        let retired = await client.remoteConfigWaiterCountForTesting()
        XCTAssertEqual(retired, 0)
        let fresh = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertTrue(fresh.duelLeaguesEnabled)
        let cachedCalls = await harness.calls
        XCTAssertEqual(cachedCalls, 1)
    }

    func testStaticConfigCancelledOnlyWaiterCannotPublish() async {
        let suite = "RemoteConfigCancelled-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let harness = RemoteConfigHarness()
        let clock = RemoteConfigTestClock()
        let client = SupabaseSyncClient(remoteConfigFetch: { _ in await harness.fetch() },
                                        remoteConfigClock: { clock.now() })
        let pending = Task { await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!) }
        await harness.waitForRequest()
        pending.cancel()
        await harness.release(Data(#"{"duelLeaguesEnabled":true}"#.utf8))
        let cancelled = await pending.value
        XCTAssertFalse(cancelled.duelLeaguesEnabled)
        let retired = await client.remoteConfigWaiterCountForTesting()
        XCTAssertEqual(retired, 0)
        let cooled = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertFalse(cooled.duelLeaguesEnabled)
        var calls = await harness.calls
        XCTAssertEqual(calls, 1)
        clock.advance(30_000_000_000)
        let resumed = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertTrue(resumed.duelLeaguesEnabled)
        calls = await harness.calls
        XCTAssertEqual(calls, 2)
    }

    func testStaticConfigFailureCooldownAndFreshCacheRecovery() async {
        let suite = "RemoteConfigCooldown-" + UUID().uuidString
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let harness = RemoteConfigHarness()
        let clock = RemoteConfigTestClock()
        await harness.release(nil)
        let client = SupabaseSyncClient(
            remoteConfigFetch: { _ in await harness.fetch() },
            remoteConfigClock: { clock.now() }
        )
        _ = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        for _ in 0..<4 {
            _ = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        }
        var calls = await harness.calls
        XCTAssertEqual(calls, 1)
        clock.advance(29_999_999_999)
        _ = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        calls = await harness.calls
        XCTAssertEqual(calls, 1)
        clock.advance(1)
        await harness.release(Data(#"{"duelLeaguesEnabled":true}"#.utf8))
        let retried = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        XCTAssertTrue(retried.duelLeaguesEnabled)
        calls = await harness.calls
        XCTAssertEqual(calls, 2)
        _ = await client.fetchRemoteConfigCached(defaults: UserDefaults(suiteName: suite)!)
        calls = await harness.calls
        XCTAssertEqual(calls, 2)
    }

    private final class OwnerState: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        private var stored: [String] = []
        private let acceptsPersistence: Bool

        init(acceptsPersistence: Bool = true) { self.acceptsPersistence = acceptsPersistence }

        func current() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return active
        }
        func retire() {
            lock.lock()
            active = false
            lock.unlock()
        }
        func persist(_ value: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard active, acceptsPersistence else { return false }
            stored.append(value)
            return true
        }
        func writes() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    private actor RefreshHarness {
        private(set) var calls = 0
        private var result: FirebaseRefreshResponse?
        private var blocked = false
        private var continuation: CheckedContinuation<FirebaseRefreshResponse?, Never>?
        private var startWaiters: [CheckedContinuation<Void, Never>] = []

        init(result: FirebaseRefreshResponse? = nil, blocked: Bool = false) {
            self.result = result
            self.blocked = blocked
        }

        func request() async -> FirebaseRefreshResponse? {
            calls += 1
            if !blocked { return result }
            return await withCheckedContinuation { continuation in
                self.continuation = continuation
                startWaiters.forEach { $0.resume() }
                startWaiters.removeAll()
            }
        }

        func waitForStart() async {
            if continuation != nil { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func complete(_ response: FirebaseRefreshResponse?) {
            let pending = continuation
            continuation = nil
            blocked = false
            result = response
            pending?.resume(returning: response)
        }

        func setResult(_ response: FirebaseRefreshResponse?) { result = response }
    }

    private func config() -> FirebaseProjectConfig {
        FirebaseProjectConfig(apiKey: "synthetic-key", projectId: FirebaseProjectConfig.approvedProjectID,
                              googleAppId: "synthetic-app", gcmSenderId: "", bundleId: FirebaseProjectConfig.approvedBundleID,
                              databaseUrl: "", storageBucket: "", isAnalyticsEnabled: false, isAdsEnabled: false)
    }

    private func admission(_ owner: OwnerState, uid: String = "known_uid",
                           generation: UUID = UUID()) -> FirebaseCallableAdmission {
        FirebaseCallableAdmission(binding: .init(projectID: FirebaseProjectConfig.approvedProjectID,
                                                  uid: uid, generation: generation),
                                  refreshToken: "synthetic-refresh",
                                  isCurrent: { owner.current() },
                                  persistRefreshToken: { owner.persist($0) })
    }

    private func response(uid: String = "known_uid", ttl: TimeInterval = 3600,
                          refresh: String = "synthetic-refresh") -> FirebaseRefreshResponse {
        FirebaseRefreshResponse(uid: uid, idToken: "synthetic.token.signature",
                                refreshToken: refresh, expiresIn: ttl)
    }

    func testExactCallableOriginAndRevocableConfigurationPermit() {
        let base = FirebaseProjectConfig.approvedCallableOrigin
        XCTAssertNotNil(FirebaseProjectConfig.approvedCallableURL(base: base, name: "duelSubmitMove"))
        XCTAssertNotNil(FirebaseProjectConfig.approvedCallableURL(base: base + "/", name: "duelSubmitMove"))
        for bad in ["http://evil.example", "https://other.example", base + ".evil.example",
                    base + ":443", base + "/other", base + "?x=1", base + "#fragment",
                    base + "//", "https://evil.example@" + String(base.dropFirst(8))] {
            XCTAssertNil(FirebaseProjectConfig.approvedCallableURL(base: bad, name: "duelSubmitMove"))
        }
        for bad in ["../duelSubmitMove", "duel/Submit", "duel?Submit", "duel#Submit", ""] {
            XCTAssertNil(FirebaseProjectConfig.approvedCallableURL(base: base, name: bad))
        }
        let permit = FirebaseConfigPermit(expiresAt: 10, issuedAt: 2)
        XCTAssertTrue(permit.admits(now: 9))
        XCTAssertFalse(permit.admits(now: 1))
        XCTAssertFalse(permit.admits(now: 10))
        permit.revoke()
        XCTAssertFalse(permit.admits(now: 1))
    }

    func testNoTrustedAdmissionAndWrongUIDDoNotRefreshOrReplaceIdentity() async {
        let harness = RefreshHarness(result: response(uid: "wrong_uid", refresh: "rotated"))
        let session = FirebaseAuthSession(refresh: { _, _ in await harness.request() }, clock: { 1000 })
        let cfg = config()
        let owner = OwnerState()
        let grant = admission(owner)
        let absent = await session.validSession(config: cfg, admission: nil)
        XCTAssertNil(absent)
        let uncalled = await harness.calls
        XCTAssertEqual(uncalled, 0)

        let wrong = await session.validSession(config: cfg, admission: grant)
        XCTAssertNil(wrong)
        XCTAssertEqual(owner.writes(), [])
        await harness.setResult(nil) // transient failure: no implicit new identity
        let unknown = await session.validSession(config: cfg, admission: grant)
        XCTAssertNil(unknown)
        XCTAssertEqual(owner.writes(), [])

        await harness.setResult(response(ttl: .infinity))
        let invalid = await session.validSession(config: cfg, admission: grant)
        XCTAssertNil(invalid)
        await harness.setResult(response())
        let exact = await session.validSession(config: cfg, admission: grant)
        XCTAssertEqual(exact?.binding.uid, "known_uid")
        let calls = await harness.calls
        XCTAssertEqual(calls, 4)
    }

    func testSingleFlightCannotAdoptAnotherOwnerAndPersistsRotationOnlyOnce() async {
        let harness = RefreshHarness(blocked: true)
        let session = FirebaseAuthSession(refresh: { _, _ in await harness.request() }, clock: { 1000 })
        let cfg = config()
        let owner = OwnerState()
        let grant = admission(owner)
        let first = Task { await session.validSession(config: cfg, admission: grant) }
        await harness.waitForStart()
        let other = admission(OwnerState(), uid: "other_uid")
        let denied = await session.validSession(config: cfg, admission: other)
        XCTAssertNil(denied)
        let second = Task { await session.validSession(config: cfg, admission: grant) }
        await harness.complete(response(refresh: "synthetic-rotated"))
        let one = await first.value
        let two = await second.value
        XCTAssertEqual(one, two)
        XCTAssertEqual(one?.binding.uid, "known_uid")
        let calls = await harness.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(owner.writes(), ["synthetic-rotated"])
    }

    func testOwnerRetirementOrUnconfirmedRotationCannotReturnToken() async {
        let harness = RefreshHarness(blocked: true)
        let session = FirebaseAuthSession(refresh: { _, _ in await harness.request() }, clock: { 1000 })
        let cfg = config()
        let owner = OwnerState()
        let grant = admission(owner)
        let pending = Task { await session.validSession(config: cfg, admission: grant) }
        await harness.waitForStart()
        owner.retire()
        await harness.complete(response(refresh: "synthetic-rotated"))
        let revoked = await pending.value
        XCTAssertNil(revoked)
        XCTAssertEqual(owner.writes(), [])
        let again = await session.validSession(config: cfg, admission: grant)
        XCTAssertNil(again)

        let failing = OwnerState(acceptsPersistence: false)
        let unconfirmed = await session.validSession(config: cfg, admission: admission(failing))
        XCTAssertNil(unconfirmed)
        XCTAssertEqual(failing.writes(), [])
    }

    func testPrivateRouteRejectsUnknownExpiredOriginAndMissingAdmissionWithoutLegacyFallback() {
        let base = FirebaseProjectConfig.approvedCallableOrigin
        let live = FirebaseConfigPermit(expiresAt: 10, issuedAt: 2)
        XCTAssertTrue(FirebaseCallableRouteAdmission.allows(backend: "firebase", callableBase: base,
            configFresh: live.admits(now: 9), trustedAdmission: true))
        for backend in ["", "unknown", "supabase", "Firebase"] {
            XCTAssertFalse(FirebaseCallableRouteAdmission.allows(backend: backend, callableBase: base,
                configFresh: true, trustedAdmission: true))
        }
        for origin in ["", "https://other.example", base + "/other", base + "?x=1"] {
            XCTAssertFalse(FirebaseCallableRouteAdmission.allows(backend: "firebase", callableBase: origin,
                configFresh: true, trustedAdmission: true))
        }
        XCTAssertFalse(FirebaseCallableRouteAdmission.allows(backend: "firebase", callableBase: base,
            configFresh: live.admits(now: 10), trustedAdmission: true))
        XCTAssertFalse(FirebaseCallableRouteAdmission.allows(backend: "firebase", callableBase: base,
            configFresh: true, trustedAdmission: false))
        live.revoke()
        XCTAssertFalse(FirebaseCallableRouteAdmission.allows(backend: "firebase", callableBase: base,
            configFresh: live.admits(now: 9), trustedAdmission: true))
        XCTAssertFalse(SupabaseSyncClient.legacySupabaseEnabled)
    }

    func testActualUnboundPrivateOperationsReturnUnavailableWithoutPassiveCacheOrRegistration() async {
        // No remote config fetch or real credential. Every public call below
        // has no mounted auth receipt and is denied at the method boundary.
        let client = SupabaseSyncClient()
        let before = await client.privateTransportStateCountForTesting()
        XCTAssertEqual(before, 0)
        let registered = await client.duelRegisterToken(installId: "fixture-peer", secretToken: "fixture-token")
        let logged = await client.logAnonymousFunnelEvent(installId: "fixture-peer", eventName: "fixture")
        let snapshot = await client.pushSyncSnapshot(syncCode: "fixture-code", payloadData: Data("{}".utf8))
        let buddy = await client.upsertStudyBuddyProfile(installId: "fixture-peer", buddyCode: "fixture-code",
            displayAlias: "Fixture", weeklyActiveDays: 1, weeklyGoalDays: 3, lastActiveDay: nil)
        let match = await client.duelMatchmake(installId: "fixture-peer", secretToken: "fixture-token", action: "join")
        let enroll = await client.duelChampionshipEnroll(installId: "fixture-peer", secretToken: "fixture-token",
            weekKey: "fixture-week", alias: "Fixture")
        let moves = await client.duelFetchMatchAndMoves(matchId: "fixture-match")
        XCTAssertFalse(registered)
        XCTAssertFalse(logged)
        XCTAssertFalse(snapshot)
        XCTAssertNil(buddy)
        XCTAssertEqual(match.status, "error")
        XCTAssertEqual(match.error, "OFFLINE")
        XCTAssertNil(match.match)
        XCTAssertFalse(enroll)
        XCTAssertNil(moves.0)
        XCTAssertTrue(moves.1.isEmpty)
        let after = await client.privateTransportStateCountForTesting()
        XCTAssertEqual(after, before)
    }

    func testApprovedRTDBOriginPinsEuropeWest1AndNarrowChildPaths() {
        let good = "https://zabonomuz-default-rtdb.europe-west1.firebasedatabase.app"
        XCTAssertEqual(FirebaseProjectConfig.approvedRTDBOrigin(good)?.absoluteString, good)
        XCTAssertEqual(FirebaseProjectConfig.approvedRTDBOrigin(good + "/")?.absoluteString, good)
        for bad in [
            "",
            "http://zabonomuz-default-rtdb.europe-west1.firebasedatabase.app",
            "https://zabonomuz-default-rtdb.firebaseio.com",
            "https://other-project-default-rtdb.europe-west1.firebasedatabase.app",
            "https://zabonomuz-default-rtdb.asia-southeast1.firebasedatabase.app",
            good + ":443",
            good + "/live",
            good + "?x=1",
            good + "#x",
        ] {
            XCTAssertNil(FirebaseProjectConfig.approvedRTDBOrigin(bad), bad)
        }
        XCTAssertNotNil(FirebaseProjectConfig.approvedRTDBLiveChildURL(base: good, matchId: "match-1", child: "h", idToken: "tok"))
        XCTAssertNotNil(FirebaseProjectConfig.approvedRTDBLiveChildURL(base: good, matchId: "match-1", child: "last", idToken: "tok"))
        XCTAssertNil(FirebaseProjectConfig.approvedRTDBLiveChildURL(base: good, matchId: "match-1", child: "used", idToken: "tok"))
        XCTAssertNil(FirebaseProjectConfig.approvedRTDBLiveChildURL(base: "https://zabonomuz-default-rtdb.firebaseio.com", matchId: "match-1", child: "h", idToken: "tok"))
    }

    func testClientSyncBudgetEnforces900KbCapAnd5MinCooldown() {
        let now: TimeInterval = 1_000_000
        XCTAssertNil(SupabaseSyncClient.validateClientSyncPushBudget(payloadBytes: 120, lastPushAt: nil, now: now))
        XCTAssertNil(SupabaseSyncClient.validateClientSyncPushBudget(payloadBytes: 900_000, lastPushAt: now - 300, now: now))
        XCTAssertEqual(SupabaseSyncClient.validateClientSyncPushBudget(payloadBytes: 0, lastPushAt: nil, now: now), "PAYLOAD_TOO_LARGE")
        XCTAssertEqual(SupabaseSyncClient.validateClientSyncPushBudget(payloadBytes: 900_001, lastPushAt: nil, now: now), "PAYLOAD_TOO_LARGE")
        XCTAssertEqual(SupabaseSyncClient.validateClientSyncPushBudget(payloadBytes: 120, lastPushAt: now - 299, now: now), "SYNC_COOLDOWN_ACTIVE")
    }

    func testParseMatchDictCapturesV1GenerationRevisionLexiconAndChampWeek() {
        let dict: [String: Any] = [
            "g": "gen-ios-1",
            "r": 12,
            "lv": "lex-v2",
            "champWeek": "2026-W52",
            "l": "en",
            "f": "classic",
            "tp": "per_turn_45s",
            "p1": "u1",
            "p2": "u2",
            "st": "active",
            "turn": "u2",
            "seq": 3,
            "req": "t",
            "minL": 2,
            "dl": 1_766_172_050_000,
            "l1": 3,
            "l2": 3,
        ]
        let match = SupabaseSyncClient.parseMatchDict(dict, fallbackId: "match-ios-1")
        XCTAssertEqual(match?.generation, "gen-ios-1")
        XCTAssertEqual(match?.revision, 12)
        XCTAssertEqual(match?.lexiconVersion, "lex-v2")
        XCTAssertEqual(match?.champWeek, "2026-W52")
    }

    func testDeletionRequestAcknowledgementIsNeverCompletion() throws {
        let op = "12345678-1234-4123-8123-123456789abc"
        func decode(_ body: [String: Any]) throws -> SupabaseSyncClient.AccountDeletionPendingReceipt? {
            try SupabaseSyncClient.AccountDeletionPendingReceipt.decode(
                JSONSerialization.data(withJSONObject: body), expectedOperation: op)
        }
        let requested: [String: Any] = ["requestAccepted": true, "deletionCompleted": false,
            "operationId": op, "status": "requested", "replayed": false]
        XCTAssertEqual(try decode(requested)?.operationID, op)
        XCTAssertEqual(try decode(requested)?.replayed, false)
        var replay = requested; replay["replayed"] = true
        XCTAssertEqual(try decode(replay)?.replayed, true)
        for (key, value) in [("requestAccepted", 1 as Any), ("deletionCompleted", true as Any),
            ("deletionCompleted", 0 as Any), ("status", "completed" as Any),
            ("operationId", "98765432-1234-4123-8123-123456789abc" as Any),
            ("replayed", 1 as Any)] {
            var invalid = requested; invalid[key] = value
            XCTAssertNil(try decode(invalid))
        }
        XCTAssertNil(try decode(["requestAccepted": true]))
        var extra = requested; extra["uid"] = "foreign"
        XCTAssertNil(try decode(extra))
    }

    @MainActor
    func testDeletionOwnerWitnessRetiresForProfileAndModeABA() throws {
        let suite = "DeletionOwnerWitness-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let originalProfile = settings.activeProfileId
        let owner = try XCTUnwrap(settings.deletionOwnerWitness())
        XCTAssertTrue(settings.ownsDeletionOwner(owner))
        settings.activeProfileId = "fixture-other"
        settings.activeProfileId = originalProfile
        XCTAssertFalse(owner.isCurrent)
        XCTAssertFalse(settings.ownsDeletionOwner(owner))

        let beforeMode = try XCTUnwrap(settings.deletionOwnerWitness())
        let originalMode = settings.studyMode
        let otherMode = try XCTUnwrap(DictionaryMode.allCases.first { $0 != originalMode })
        settings.studyMode = otherMode
        settings.studyMode = originalMode
        XCTAssertFalse(beforeMode.isCurrent)

        let beforeRestore = try XCTUnwrap(settings.deletionOwnerWitness())
        settings.invalidateSavedWordRoutes()
        XCTAssertFalse(beforeRestore.isCurrent)
        let fresh = try XCTUnwrap(settings.deletionOwnerWitness())
        XCTAssertTrue(fresh.isCurrent)
        XCTAssertFalse(AccountDeletionPermit().owns(fresh))
    }

    // Simulate a deferred refresh callback: the actual production write wraps
    // this same locked scope. After owner or view ABA, body must not execute.
    func testDeletionScopeRejectsDeferredRefreshAfterOwnerOrVisitABA() throws {
        let owner = AccountDeletionPermit()
        let visit = AccountDeletionPermit(active: false)
        XCTAssertNil(visit.capture())
        visit.retire()
        let original = AccountDeletionScope(owner: try XCTUnwrap(owner.capture()),
                                            visit: try XCTUnwrap(visit.capture()))
        var writes = 0
        XCTAssertEqual(original.withCurrent { writes += 1; return true }, true)
        owner.retire()
        owner.retire()
        XCTAssertFalse(original.isCurrent)
        XCTAssertNil(original.withCurrent { writes += 1; return true })
        XCTAssertEqual(writes, 1)
        let next = AccountDeletionScope(owner: try XCTUnwrap(owner.capture()),
                                        visit: try XCTUnwrap(visit.capture()))
        visit.retire(active: false)
        XCTAssertNil(visit.capture())
        visit.retire()
        XCTAssertFalse(next.isCurrent)
        XCTAssertNil(next.withCurrent { writes += 1; return true })
        XCTAssertEqual(writes, 1)
        let replacement = AccountDeletionScope(owner: try XCTUnwrap(owner.capture()),
                                               visit: try XCTUnwrap(visit.capture()))
        XCTAssertEqual(replacement.withCurrent { writes += 1; return true }, true)
        XCTAssertEqual(writes, 2)
    }

    func testDeletionOwnerOrVisitABADuringDeferredAuthRefreshCannotPersistOrReturnToken() async throws {
        for retireOwner in [true, false] {
            let harness = RefreshHarness(blocked: true)
            let session = FirebaseAuthSession(refresh: { _, _ in await harness.request() }, clock: { 1000 })
            let owner = AccountDeletionPermit(), visit = AccountDeletionPermit()
            let scope = AccountDeletionScope(owner: try XCTUnwrap(owner.capture()), visit: try XCTUnwrap(visit.capture()))
            let persisted = OwnerState()
            let grant = FirebaseCallableAdmission(
                binding: .init(projectID: FirebaseProjectConfig.approvedProjectID, uid: "known_uid", generation: UUID()),
                refreshToken: "synthetic-refresh", isCurrent: { scope.isCurrent },
                persistRefreshToken: { value in scope.withCurrent { persisted.persist(value) } == true })
            let cfg = config()
            let pending = Task { await session.validSession(config: cfg, admission: grant) }
            await harness.waitForStart()
            let retired = retireOwner ? owner : visit
            retired.retire(active: false)
            retired.retire()
            await harness.complete(response(refresh: "synthetic-rotated"))
            let result = await pending.value
            XCTAssertNil(result)
            XCTAssertEqual(persisted.writes(), [])
            XCTAssertFalse(grant.isAdmitted)
            XCTAssertFalse(grant.persistRefreshToken("late"))
            XCTAssertEqual(persisted.writes(), [])
        }
    }

    @MainActor
    func testDeletionTransportRemainsHeldBeforeAnyCredentialAdmission() async {
        XCTAssertFalse(FirebaseOnlinePilotRuntime.hasAtomicDeletionDispatch)
        let admission = FirebaseCallableAdmission(
            binding: .init(projectID: FirebaseProjectConfig.approvedProjectID, uid: "fixture-uid", generation: UUID()),
            refreshToken: "fixture-refresh", isCurrent: { XCTFail("Held deletion must not begin credential admission"); return true },
            persistRefreshToken: { _ in XCTFail("Held deletion must not refresh"); return false },
            ownerEpoch: "12345678-1234-4123-8123-123456789abc",
            appCheckToken: { XCTFail("Held deletion must not ask for App Check"); return nil })
        let receipt = await SupabaseSyncClient.shared.requestExactAccountDeletion(installId: "fixture-install",
            operationId: "98765432-1234-4123-8123-123456789abc", admission: admission)
        XCTAssertNil(receipt)
    }

    func testStoredDeletionBindingAndPendingOperationSurviveSecureRecordEncoding() throws {
        let epoch = "12345678-1234-4123-8123-123456789abc", operation = "98765432-1234-4123-8123-123456789abc"
        let legacy = try JSONDecoder().decode(StoredFirebaseAccount.self,
            from: Data(#"{"uid":"test-uid","refreshToken":"test-refresh","ownerEpoch":"12345678-1234-4123-8123-123456789abc"}"#.utf8))
        XCTAssertNil(legacy.registeredInstallID)
        XCTAssertFalse(legacy.permitsDeletion(existingInstallID: "install-1"))
        var account = StoredFirebaseAccount(uid: "test-uid", refreshToken: "test-refresh", ownerEpoch: epoch, alias: nil,
            pendingDeletionOperationID: operation, registeredInstallID: "install-1")
        XCTAssertTrue(account.permitsDeletion(existingInstallID: "install-1"))
        XCTAssertFalse(account.permitsDeletion(existingInstallID: "install-2"))
        let decoded = try JSONDecoder().decode(StoredFirebaseAccount.self, from: JSONEncoder().encode(account))
        XCTAssertEqual(decoded, account)
        XCTAssertEqual(decoded.pendingDeletionOperationID, operation)
        account.ownerEpoch = nil
        XCTAssertFalse(account.permitsDeletion(existingInstallID: "install-1"))
        account.ownerEpoch = epoch
        account.pendingDeletionOperationID = "invalid"
        XCTAssertFalse(account.permitsDeletion(existingInstallID: "install-1"))
    }

    @MainActor
    func testHeldPilotNeverAdmitsLegacyQueueOrFriendCall() async {
        XCTAssertFalse(FirebaseOnlinePilotRuntime.hasVerifiedProvider)
        let queue = FirebaseRankedQueueProvider.shared
        let k = RankedQueueKey(generation: UUID(), language: "en", timerPolicy: "per_turn_30s",
            matchFormat: "classic", topicFilter: "", championship: false)
        let enqueue = await queue.enqueue(k, admits: { true })
        let observe = await queue.observe(k, admits: { true })
        let cancel = await queue.cancel(k, admits: { true })
        let ready = await queue.sendReady(k)
        let decline = await queue.sendDecline(k)
        for reply in [enqueue, observe, cancel, ready, decline] {
            guard case .unconfirmed = reply else { return XCTFail("Held route returned an authoritative queue outcome") }
        }
        let invite = await queue.createFriendInvite(installId: "fixture-install")
        XCTAssertNil(invite)
        let join = await queue.joinFriendInvite(installId: "fixture-install", code: "ABCDEF")
        XCTAssertNil(join.match)
    }

    @MainActor
    func testHeldEventProviderCannotBindOrObserveEvenAnApparentMatch() async {
        let objects = [NSObject(), NSObject(), NSObject()]
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: "fixture",
            createdAtMs: 1, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(objects[1]),
            containerID: ObjectIdentifier(objects[2]))
        let generation = "12345678-1234-4123-8123-123456789abc"
        let request = DuelMatchEventRequest(launchID: UUID(), visitID: UUID(), foregroundGeneration: UUID(),
            owner: owner, installID: "fixture-install", matchID: generation, language: "en",
            matchFormat: "classic", timerPolicy: "per_turn_30s", topicFilter: "", resumeAfterCursor: nil)
        let provider = FirebaseDuelMatchEventProviderFactory.make()
        XCTAssertNil(provider.bind(request))
        let forged = DuelMatchEventBinding(id: UUID(), providerID: provider.id, request: request,
            participantUID: "fixture-uid", serverGeneration: generation)
        XCTAssertFalse(provider.isCurrent(forged))
        do {
            var iterator = provider.events(forged).makeAsyncIterator()
            let event = try await iterator.next()
            XCTAssertNil(event)
        } catch { XCTFail("Held event stream should terminate without observation") }
    }

    func testRegistrationEchoRequiredBeforeMountOrDeletionAssociation() throws {
        let epoch = "12345678-1234-4123-8123-123456789abc"
        let valid: [String: Any] = ["ok": true, "uid": "fixture-uid", "installId": "fixture-install",
            "ownerEpoch": epoch, "replayed": false]
        func decode(_ body: [String: Any]) throws -> SupabaseSyncClient.RegistrationResult? {
            try SupabaseSyncClient.RegistrationResult.decode(JSONSerialization.data(withJSONObject: body),
                expectedUID: "fixture-uid", expectedInstall: "fixture-install")
        }
        XCTAssertEqual(try decode(valid)?.ownerEpoch, epoch)
        for (key, value) in [("ok", 1 as Any), ("uid", "other-uid" as Any), ("installId", "other-install" as Any),
            ("ownerEpoch", "wrong" as Any), ("replayed", 1 as Any)] {
            var invalid = valid; invalid[key] = value
            XCTAssertNil(try decode(invalid))
        }
    }

    func testAppCheckCacheNeverReturnsExpiredOrNearExpiryCredentials() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let token = "fixture-token"
        XCTAssertEqual(FirebaseAppCheckTokenBox.usableToken(token, expiresAt: now.addingTimeInterval(61), now: now), token)
        for offset in [-1.0, 0, 59, 60] {
            XCTAssertNil(FirebaseAppCheckTokenBox.usableToken(token, expiresAt: now.addingTimeInterval(offset), now: now))
        }
        XCTAssertNil(FirebaseAppCheckTokenBox.usableToken(nil, expiresAt: now.addingTimeInterval(200), now: now))
        XCTAssertNil(FirebaseAppCheckTokenBox.usableToken(" ", expiresAt: now.addingTimeInterval(200), now: now))
        XCTAssertNil(FirebaseAppCheckTokenBox.usableToken(token, expiresAt: now.addingTimeInterval(200), now: now,
            minRemainingSeconds: .nan))
        XCTAssertNil(FirebaseAppCheckTokenBox.usableToken(token, expiresAt: now.addingTimeInterval(120), now: now,
            minRemainingSeconds: 120))
        XCTAssertEqual(FirebaseAppCheckTokenBox.usableToken(token, expiresAt: now.addingTimeInterval(121), now: now,
            minRemainingSeconds: 120), token)
    }

    private final class AppCheckDispatchFixture: @unchecked Sendable {
        private let lock = NSLock()
        private var current = true
        private var cached: String? = "initial-appcheck"
        private var retireOnRead = false
        func isCurrent() -> Bool { lock.withLock { current } }
        func token() -> String? {
            lock.withLock {
                if retireOnRead { current = false }
                return cached
            }
        }
        func replace(_ token: String?) { lock.withLock { cached = token } }
        func retireDuringRead() { lock.withLock { retireOnRead = true } }
    }

    func testAppCheckDispatchReReadsAfterRefreshAndRejectsRetiredOrReplacedHeader() {
        let f = AppCheckDispatchFixture()
        let admission = FirebaseCallableAdmission(binding: .init(projectID: FirebaseProjectConfig.approvedProjectID,
            uid: "fixture-uid", generation: UUID()), refreshToken: "fixture-refresh",
            isCurrent: { f.isCurrent() }, persistRefreshToken: { _ in true }, appCheckToken: { f.token() })
        XCTAssertNotNil(admission.currentAppCheckForDispatch())
        // Simulates rotation during an awaited Firebase ID-token refresh:
        // the preflight token is deliberately not retained as the header.
        f.replace("replacement-appcheck")
        XCTAssertEqual(admission.currentAppCheckForDispatch(), "replacement-appcheck")
        XCTAssertFalse(admission.sameAppCheckForDispatch("initial-appcheck"))
        XCTAssertTrue(admission.sameAppCheckForDispatch("replacement-appcheck"))
        f.replace(nil)
        XCTAssertFalse(admission.sameAppCheckForDispatch("replacement-appcheck"))
        f.replace("valid-appcheck")
        f.retireDuringRead()
        XCTAssertNil(admission.currentAppCheckForDispatch())
    }

}
