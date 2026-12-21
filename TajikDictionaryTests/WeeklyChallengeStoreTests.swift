import SwiftData
import XCTest
@testable import TajikDictionary

/// Persistence tests for Weekly Challenges (WEEKLY_CHALLENGES.md §3, §4, §6, §7):
/// best-of-three attempt semantics, once-per-week quest claims, peer import upsert rules,
/// backward-compatible `ProfileStatsSnapshot` decoding and the `ProfileBackup v1` round trip.
final class WeeklyChallengeStoreTests: XCTestCase {

    // MARK: - Fixtures

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            WeeklyChallengeRecord.self,
            LeaderboardPeerEntry.self,
            DailyStudyLog.self,
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func makeCode(
        senderTag: Int,
        weekIndex: Int = 50,
        score: Int,
        accuracy: Int = 90,
        streakDays: Int = 7,
        weeklyXp: Int = 300,
        avatarIndex: Int = 2,
        platform: ChallengeCodePlatform = .ios,
        name: String = "Peer"
    ) -> ChallengeCodeData {
        ChallengeCodeData(
            weekIndex: weekIndex,
            mode: .tjRu,
            platform: platform,
            score: score,
            accuracy: accuracy,
            streakDays: streakDays,
            avatarIndex: avatarIndex,
            weeklyXp: weeklyXp,
            senderTag: senderTag,
            name: name
        )
    }

    // MARK: - Best-of-three attempts (§3.3)

    @MainActor
    func testRecordKeepsBestOfThreeRankedAttempts() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let weekKey = "2026-W50"
        let base = Date(timeIntervalSince1970: 1_765_000_000)

        // First ranked attempt establishes the record.
        var record = WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 800, accuracy: 90,
            streakDays: 5, weeklyXp: 100, now: base
        )
        XCTAssertEqual(record.attempts, 1)
        XCTAssertEqual(record.bestScore, 800)
        XCTAssertEqual(record.bestAccuracy, 90)
        XCTAssertEqual(record.bestStreakDays, 5)
        XCTAssertEqual(record.bestWeeklyXp, 100)
        XCTAssertEqual(record.lastPlayedAt, base)

        // Higher score wins; accuracy is paired with the best score.
        record = WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 900, accuracy: 80,
            streakDays: 3, weeklyXp: 250, now: base.addingTimeInterval(60)
        )
        XCTAssertEqual(record.attempts, 2)
        XCTAssertEqual(record.bestScore, 900)
        XCTAssertEqual(record.bestAccuracy, 80)
        XCTAssertEqual(record.bestStreakDays, 5)
        XCTAssertEqual(record.bestWeeklyXp, 250)

        // Equal score with higher accuracy replaces the accuracy (tie-break rule).
        record = WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 900, accuracy: 85,
            streakDays: 12, weeklyXp: 340, now: base.addingTimeInterval(120)
        )
        XCTAssertEqual(record.attempts, 3)
        XCTAssertEqual(record.bestScore, 900)
        XCTAssertEqual(record.bestAccuracy, 85)
        XCTAssertEqual(record.bestStreakDays, 12)
        XCTAssertEqual(record.bestWeeklyXp, 340)

        // Lower score never replaces the best result.
        record = WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 300, accuracy: 100,
            streakDays: 1, weeklyXp: 10, now: base.addingTimeInterval(180)
        )
        XCTAssertEqual(record.attempts, 3)
        XCTAssertEqual(record.bestScore, 900)
        XCTAssertEqual(record.bestAccuracy, 85)

        // Fourth completion is unranked practice: no attempt count change, no best replacement,
        // only lastPlayedAt moves (spec §3.3).
        let practiceNow = base.addingTimeInterval(240)
        record = WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 1000, accuracy: 100,
            streakDays: 99, weeklyXp: 999, now: practiceNow
        )
        XCTAssertEqual(record.attempts, 3)
        XCTAssertEqual(record.bestScore, 900)
        XCTAssertEqual(record.bestAccuracy, 85)
        XCTAssertEqual(record.bestStreakDays, 12)
        XCTAssertEqual(record.bestWeeklyXp, 340)
        XCTAssertEqual(record.lastPlayedAt, practiceNow)

        // One row per week key, and other weeks are isolated.
        _ = WeeklyChallengeStore.record(
            context, weekKey: "2026-W51", score: 500, accuracy: 50,
            streakDays: 2, weeklyXp: 20, now: base
        )
        XCTAssertEqual(WeeklyChallengeStore.current(context, weekKey: weekKey)?.attempts, 3)
        XCTAssertEqual(WeeklyChallengeStore.current(context, weekKey: "2026-W51")?.attempts, 1)
        XCTAssertNil(WeeklyChallengeStore.current(context, weekKey: "2026-W49"))
        let allRecords = try context.fetch(FetchDescriptor<WeeklyChallengeRecord>())
        XCTAssertEqual(allRecords.count, 2)
    }

    // MARK: - Quest claims (§4)

    @MainActor
    func testClaimFlagsAreOncePerWeek() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let weekKey = "2026-W50"

        // Nothing to claim before the sprint has produced a record.
        XCTAssertFalse(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .sprint))

        WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 860, accuracy: 92,
            streakDays: 4, weeklyXp: 200
        )

        // Sprint: once only.
        XCTAssertTrue(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .sprint))
        XCTAssertFalse(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .sprint))
        XCTAssertEqual(WeeklyChallengeStore.current(context, weekKey: weekKey)?.sprintXpClaimed, true)

        // Explorer: once only.
        XCTAssertTrue(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .explorer))
        XCTAssertFalse(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .explorer))
        XCTAssertEqual(WeeklyChallengeStore.current(context, weekKey: weekKey)?.explorerXpClaimed, true)

        // Habit: once only, and it also records the granted shield flag.
        XCTAssertTrue(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .habit))
        XCTAssertFalse(WeeklyChallengeStore.claim(context, weekKey: weekKey, quest: .habit))
        let record = try XCTUnwrap(WeeklyChallengeStore.current(context, weekKey: weekKey))
        XCTAssertTrue(record.habitXpClaimed)
        XCTAssertTrue(record.shieldGranted)

        // A new week starts unclaimed.
        WeeklyChallengeStore.record(
            context, weekKey: "2026-W51", score: 700, accuracy: 80,
            streakDays: 1, weeklyXp: 50
        )
        XCTAssertTrue(WeeklyChallengeStore.claim(context, weekKey: "2026-W51", quest: .habit))
    }

    // MARK: - Bonus XP (§4)

    @MainActor
    func testAddBonusXpUsesTodaysDailyStudyLog() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let dateKey = WordGameEngine.dateKey(for: now)

        WeeklyChallengeStore.addBonusXp(context, xp: 75, now: now)
        var logs = try context.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.dateKey, dateKey)
        XCTAssertEqual(logs.first?.xpEarned, 75)
        XCTAssertEqual(logs.first?.wordsReviewed, 0)

        // Subsequent rewards add to the same row.
        WeeklyChallengeStore.addBonusXp(context, xp: 25, now: now)
        logs = try context.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.xpEarned, 100)

        // Existing round XP is preserved and incremented.
        let another = now.addingTimeInterval(86_400)
        let anotherKey = WordGameEngine.dateKey(for: another)
        context.insert(DailyStudyLog(dateKey: anotherKey, xpEarned: 40))
        WeeklyChallengeStore.addBonusXp(context, xp: 5, now: another)
        let otherLog = try XCTUnwrap(try context.fetch(FetchDescriptor<DailyStudyLog>())
            .first(where: { $0.dateKey == anotherKey }))
        XCTAssertEqual(otherLog.xpEarned, 45)

        // Zero XP is a no-op.
        WeeklyChallengeStore.addBonusXp(context, xp: 0, now: another)
        XCTAssertEqual(try context.fetch(FetchDescriptor<DailyStudyLog>()).count, 2)
    }

    // MARK: - Peer imports (§6.3)

    @MainActor
    func testImportPeerUpsertRules() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        // Sender tag 0 is never a valid peer.
        XCTAssertFalse(WeeklyChallengeStore.importPeer(
            context, code: makeCode(senderTag: 0, score: 900), weekKey: "2026-W50", weekIndex: 50, now: now
        ))
        XCTAssertTrue(WeeklyChallengeStore.peers(context).isEmpty)

        // Insert.
        XCTAssertTrue(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 50, score: 700, accuracy: 70, name: "Ann"),
            weekKey: "2026-W50", weekIndex: 50, now: now
        ))
        var peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.senderTag, 42)
        XCTAssertEqual(peer.name, "Ann")
        XCTAssertEqual(peer.score, 700)
        XCTAssertEqual(peer.weekIndex, 50)
        XCTAssertEqual(peer.weekKey, "2026-W50")
        XCTAssertEqual(peer.platform, "ios")

        // Same week, lower score is ignored.
        XCTAssertFalse(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 50, score: 600, accuracy: 100, name: "Cheater"),
            weekKey: "2026-W50", weekIndex: 50, now: now.addingTimeInterval(10)
        ))
        peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.score, 700)
        XCTAssertEqual(peer.name, "Ann")

        // Same week, equal score replaces (refresh name/accuracy).
        XCTAssertTrue(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 50, score: 700, accuracy: 80, name: "Ann B"),
            weekKey: "2026-W50", weekIndex: 50, now: now.addingTimeInterval(20)
        ))
        peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.score, 700)
        XCTAssertEqual(peer.accuracy, 80)
        XCTAssertEqual(peer.name, "Ann B")

        // Same week, higher score replaces.
        XCTAssertTrue(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 50, score: 800, accuracy: 95),
            weekKey: "2026-W50", weekIndex: 50, now: now.addingTimeInterval(30)
        ))
        peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.score, 800)

        // Older week is ignored even with a higher score.
        XCTAssertFalse(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 49, score: 1000, accuracy: 100),
            weekKey: "2026-W49", weekIndex: 49, now: now.addingTimeInterval(40)
        ))
        peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.weekIndex, 50)
        XCTAssertEqual(peer.score, 800)

        // Newer week replaces regardless of score, and the platform round-trips.
        XCTAssertTrue(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 42, weekIndex: 51, score: 650, accuracy: 65, platform: .android, name: ""),
            weekKey: "2026-W51", weekIndex: 51, now: now.addingTimeInterval(50)
        ))
        peer = try XCTUnwrap(WeeklyChallengeStore.peers(context).first)
        XCTAssertEqual(peer.weekIndex, 51)
        XCTAssertEqual(peer.weekKey, "2026-W51")
        XCTAssertEqual(peer.score, 650)
        XCTAssertEqual(peer.platform, "android")
        XCTAssertNil(peer.name, "Empty names are stored as nil")

        // Peers are ranked by score, then accuracy.
        XCTAssertTrue(WeeklyChallengeStore.importPeer(
            context,
            code: makeCode(senderTag: 99, weekIndex: 51, score: 900, accuracy: 90, name: "Zoe"),
            weekKey: "2026-W51", weekIndex: 51, now: now
        ))
        XCTAssertEqual(WeeklyChallengeStore.peers(context).map(\.senderTag), [99, 42])
        XCTAssertEqual(try context.fetch(FetchDescriptor<LeaderboardPeerEntry>()).count, 2)

        // Clearing removes every peer but leaves the weekly record untouched.
        WeeklyChallengeStore.clearPeers(context)
        XCTAssertTrue(WeeklyChallengeStore.peers(context).isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<LeaderboardPeerEntry>()).count, 0)
    }

    // MARK: - ProfileStatsSnapshot decoding (§7)

    func testProfileStatsSnapshotDecodesLegacyJSONWithoutWeeklyKeys() throws {
        let legacyJSON = """
        {
          "profileId" : "default",
          "currentStreakDays" : 4,
          "longestStreakDays" : 9,
          "totalXp" : 1234,
          "masteredCount" : 12,
          "knownWordsCount" : 300,
          "todayReviewed" : 7,
          "dailyGoal" : 10,
          "cefrCode" : "A2",
          "lastActiveDateKey" : "2026-12-06"
        }
        """
        let decoded = try JSONDecoder().decode(ProfileStatsSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.profileId, "default")
        XCTAssertEqual(decoded.currentStreakDays, 4)
        XCTAssertEqual(decoded.longestStreakDays, 9)
        XCTAssertEqual(decoded.totalXp, 1234)
        XCTAssertEqual(decoded.masteredCount, 12)
        XCTAssertEqual(decoded.knownWordsCount, 300)
        XCTAssertEqual(decoded.todayReviewed, 7)
        XCTAssertEqual(decoded.dailyGoal, 10)
        XCTAssertEqual(decoded.cefrCode, "A2")
        XCTAssertEqual(decoded.lastActiveDateKey, "2026-12-06")
        XCTAssertEqual(decoded.weeklyWeekKey, "")
        XCTAssertEqual(decoded.weeklyScore, 0)
        XCTAssertEqual(decoded.weeklyAccuracy, 0)
        XCTAssertEqual(decoded.weeklyXp, 0)

        // Even an almost-empty legacy object decodes to defaults instead of throwing.
        let minimal = try JSONDecoder().decode(ProfileStatsSnapshot.self, from: Data("{}".utf8))
        XCTAssertEqual(minimal.profileId, LearnerProfile.defaultProfileId)
        XCTAssertEqual(minimal.dailyGoal, 10)
        XCTAssertEqual(minimal.weeklyWeekKey, "")
    }

    func testProfileStatsSnapshotWeeklyRoundTrip() throws {
        let snapshot = ProfileStatsSnapshot(
            profileId: "p_abc123",
            currentStreakDays: 3,
            longestStreakDays: 8,
            totalXp: 500,
            masteredCount: 2,
            knownWordsCount: 120,
            todayReviewed: 10,
            dailyGoal: 10,
            cefrCode: "B1",
            lastActiveDateKey: "2026-12-07",
            weeklyWeekKey: "2026-W50",
            weeklyScore: 860,
            weeklyAccuracy: 92,
            weeklyXp: 340
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(ProfileStatsSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)

        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(object["weeklyWeekKey"] as? String, "2026-W50")
        XCTAssertEqual(object["weeklyScore"] as? Int, 860)
        XCTAssertEqual(object["weeklyAccuracy"] as? Int, 92)
        XCTAssertEqual(object["weeklyXp"] as? Int, 340)
    }

    // MARK: - ProfileBackup v1 weekly challenges (§7)

    private func makeProfileEntry(
        weeklyChallenges: [FavoritesBackup.WeeklyChallengeRecordBackup]
    ) -> FavoritesBackup.ProfileEntryBackup {
        FavoritesBackup.ProfileEntryBackup(
            profile: LearnerProfile.defaultProfile(),
            settings: FavoritesBackup.ProfileSettingsBackup(dailyGoal: 10),
            favorites: [],
            flashcards: [],
            dailyLogs: [],
            weeklyChallenges: weeklyChallenges
        )
    }

    func testProfileBackupRoundTripIncludesWeeklyChallenges() throws {
        let record = FavoritesBackup.WeeklyChallengeRecordBackup(
            weekKey: "2026-W50",
            bestScore: 860,
            bestAccuracy: 92,
            attempts: 2,
            bestStreakDays: 12,
            bestWeeklyXp: 340,
            lastPlayedAt: 1_765_000_000_000,
            sprintXpClaimed: true,
            explorerXpClaimed: false,
            habitXpClaimed: true,
            shieldGranted: true
        )
        let entry = makeProfileEntry(weeklyChallenges: [record])
        let data = try FavoritesBackup.encodeProfiles(
            profiles: [entry],
            activeProfileId: LearnerProfile.defaultProfileId
        )
        let decoded = try FavoritesBackup.decodeProfiles(from: data)
        XCTAssertEqual(decoded.profiles.count, 1)
        let decodedEntry = try XCTUnwrap(decoded.profiles.first)
        XCTAssertEqual(decodedEntry.weeklyChallenges, [record])

        // The wire keys must match the cross-platform spec exactly (§7).
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        let weekly = try XCTUnwrap(profiles.first?["weeklyChallenges"] as? [[String: Any]])
        let first = try XCTUnwrap(weekly.first)
        XCTAssertEqual(
            Set(first.keys),
            Set([
                "weekKey", "bestScore", "bestAccuracy", "attempts", "bestStreakDays",
                "bestWeeklyXp", "lastPlayedAt", "sprintXpClaimed", "explorerXpClaimed",
                "habitXpClaimed", "shieldGranted",
            ])
        )
        XCTAssertEqual((first["lastPlayedAt"] as? NSNumber)?.int64Value, 1_765_000_000_000)
    }

    func testOldProfileBackupWithoutWeeklyChallengesStillDecodes() throws {
        let entry = makeProfileEntry(weeklyChallenges: [])
        let data = try FavoritesBackup.encodeProfiles(
            profiles: [entry],
            activeProfileId: LearnerProfile.defaultProfileId
        )

        // Simulate a backup written before Weekly Challenges: no `weeklyChallenges` key at all.
        var root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var profiles = try XCTUnwrap(root["profiles"] as? [[String: Any]])
        profiles[0].removeValue(forKey: "weeklyChallenges")
        root["profiles"] = profiles
        let oldData = try JSONSerialization.data(withJSONObject: root)

        let decoded = try FavoritesBackup.decodeProfiles(from: oldData)
        XCTAssertEqual(decoded.profiles.first?.weeklyChallenges, [])
        // Re-encoding after import writes an (empty) array, which is harmless.
        let reencoded = try FavoritesBackup.encodeProfiles(
            profiles: decoded.profiles,
            activeProfileId: decoded.activeProfileId ?? LearnerProfile.defaultProfileId
        )
        let redecoded = try FavoritesBackup.decodeProfiles(from: reencoded)
        XCTAssertEqual(redecoded.profiles.first?.weeklyChallenges, [])
    }

    func testWeeklyChallengeBackupFieldsDefaultWhenMissing() throws {
        // A partially written record (only weekKey) must decode with default values.
        let json = """
        {
          "format" : "tajikdictionary.profile-backup",
          "version" : 1,
          "exportedAt" : 1765000000000,
          "activeProfileId" : "default",
          "profiles" : [
            {
              "profile" : {"id":"default","name":"Me","avatar":"🦊","color":"#087653","kind":"adult","createdAt":0},
              "settings" : {"dailyGoal":10},
              "favorites" : [],
              "progress" : [],
              "dailyLogs" : [],
              "weeklyChallenges" : [ {"weekKey":"2026-W50"} ]
            }
          ]
        }
        """
        let decoded = try FavoritesBackup.decodeProfiles(from: Data(json.utf8))
        let weekly = try XCTUnwrap(decoded.profiles.first?.weeklyChallenges.first)
        XCTAssertEqual(weekly.weekKey, "2026-W50")
        XCTAssertEqual(weekly.bestScore, 0)
        XCTAssertEqual(weekly.attempts, 0)
        XCTAssertEqual(weekly.lastPlayedAt, 0)
        XCTAssertFalse(weekly.sprintXpClaimed)
        XCTAssertFalse(weekly.shieldGranted)
    }

    // MARK: - Per-profile settings (§7)

    @MainActor
    func testSenderTagIsStable24BitAndScopedPerProfile() throws {
        let suiteName = "WeeklyChallengeStoreTests.senderTag.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        settings.studyPlan = .pro
        let defaultProfileId = settings.activeProfile.id
        let tag = settings.senderTag
        XCTAssertGreaterThanOrEqual(tag, 1)
        XCTAssertLessThanOrEqual(tag, 0xFF_FFFF)
        XCTAssertEqual(settings.senderTag(for: defaultProfileId), tag)
        XCTAssertEqual(settings.ensureSenderTag(for: defaultProfileId), tag, "tag is generated only once")
        XCTAssertEqual(defaults.integer(forKey: "sender_tag_\(defaultProfileId)"), tag)

        // Reloading the store (app relaunch) keeps the persisted tag.
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.senderTag, tag)

        // A second profile gets its own tag and switching restores each profile's value.
        let second = try XCTUnwrap(settings.addProfile(
            name: "Kid", avatar: "🐼", colorHex: "#1E6F9F", kind: .child
        ))
        let secondTag = settings.senderTag
        XCTAssertGreaterThanOrEqual(secondTag, 1)
        XCTAssertLessThanOrEqual(secondTag, 0xFF_FFFF)
        XCTAssertNotEqual(secondTag, tag, "each profile gets an independent sender tag")
        XCTAssertEqual(settings.ensureSenderTag(for: second.id), secondTag)

        settings.switchProfile(to: defaultProfileId)
        XCTAssertEqual(settings.senderTag, tag)
        XCTAssertEqual(settings.senderTag(for: second.id), secondTag)
    }

    @MainActor
    func testShowNameOnShareCardsPersistsAndIsForcedOffForChildren() throws {
        let suiteName = "WeeklyChallengeStoreTests.showName.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        settings.studyPlan = .pro
        let adultId = settings.activeProfile.id
        XCTAssertTrue(settings.showNameOnShareCards, "adult default is true")

        settings.showNameOnShareCards = false
        XCTAssertFalse(settings.showNameOnShareCards)
        XCTAssertEqual(
            defaults.object(forKey: "show_name_on_share_cards_\(adultId)") as? Bool,
            false
        )
        XCTAssertFalse(SettingsStore(defaults: defaults).showNameOnShareCards)

        // Child profiles always report false, even if the stored preference is true.
        let child = try XCTUnwrap(settings.addProfile(
            name: "Kid", avatar: "🐼", colorHex: "#1E6F9F", kind: .child
        ))
        settings.showNameOnShareCards = true
        XCTAssertFalse(settings.showNameOnShareCards, "child profiles never show their name")
        XCTAssertTrue(child.isChild)

        // The adult preference is untouched and comes back after switching.
        settings.switchProfile(to: adultId)
        XCTAssertFalse(settings.showNameOnShareCards)
        settings.showNameOnShareCards = true
        XCTAssertTrue(settings.showNameOnShareCards)
    }

    @MainActor
    func testStreakShieldsDefaultZeroAndPersistPerProfile() throws {
        let suiteName = "WeeklyChallengeStoreTests.shields.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        settings.studyPlan = .pro
        let adultId = settings.activeProfile.id
        XCTAssertEqual(settings.streakShieldsAvailable, 0)

        settings.addStreakShield()
        XCTAssertEqual(settings.streakShieldsAvailable, 1)
        settings.addStreakShield(3)
        XCTAssertEqual(settings.streakShieldsAvailable, 4)
        XCTAssertEqual(SettingsStore(defaults: defaults).streakShieldsAvailable, 4)

        // Another profile starts at zero; switching back keeps the adult's shields.
        let child = try XCTUnwrap(settings.addProfile(
            name: "Kid", avatar: "🐼", colorHex: "#1E6F9F", kind: .child
        ))
        XCTAssertEqual(settings.streakShieldsAvailable, 0)
        settings.addStreakShield(2)
        XCTAssertEqual(settings.streakShieldsAvailable, 2)
        XCTAssertEqual(child.kind, .child)

        settings.switchProfile(to: adultId)
        XCTAssertEqual(settings.streakShieldsAvailable, 4)
    }

    // MARK: - SettingsStore wiring

    @MainActor
    func testRefreshStatsFillsCurrentWeekSnapshot() throws {
        let suiteName = "WeeklyChallengeStoreTests.refreshStats.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        let profileId = settings.activeProfile.id
        let container = try makeContainer()
        let context = container.mainContext
        let weekKey = WeeklyChallengeEngine.week(for: .now).key

        WeeklyChallengeStore.record(
            context, weekKey: weekKey, score: 860, accuracy: 92,
            streakDays: 3, weeklyXp: 240
        )
        settings.refreshStats(for: profileId, context: context)

        let snapshot = try XCTUnwrap(settings.profileStats[profileId])
        XCTAssertEqual(snapshot.weeklyWeekKey, weekKey)
        XCTAssertEqual(snapshot.weeklyScore, 860)
        XCTAssertEqual(snapshot.weeklyAccuracy, 92)
        XCTAssertEqual(snapshot.weeklyXp, 240)

        // A profile with no record this week reports zeroes for the current week key.
        let otherSuite = "WeeklyChallengeStoreTests.refreshStatsEmpty.\(UUID().uuidString)"
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let emptySettings = SettingsStore(defaults: otherDefaults)
        let emptyContainer = try makeContainer()
        emptySettings.refreshStats(for: emptySettings.activeProfile.id, context: emptyContainer.mainContext)
        let emptySnapshot = try XCTUnwrap(emptySettings.profileStats[emptySettings.activeProfile.id])
        XCTAssertEqual(emptySnapshot.weeklyWeekKey, weekKey)
        XCTAssertEqual(emptySnapshot.weeklyScore, 0)
        XCTAssertEqual(emptySnapshot.weeklyAccuracy, 0)
        XCTAssertEqual(emptySnapshot.weeklyXp, 0)
    }

    // MARK: - Existing store migration

    /// Adding the two weekly entities to the schema must keep data written by the previous schema
    /// (lightweight SwiftData migration; store URL unchanged).
    @MainActor
    func testExistingStoreMigratesWhenWeeklyModelsAreAdded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WeeklyChallengeStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("learning_test.store")

        let oldSchema = Schema([
            FavoriteItem.self,
            HistoryItem.self,
            FlashcardProgress.self,
            DailyStudyLog.self,
        ])
        do {
            let oldContainer = try ModelContainer(
                for: oldSchema,
                configurations: [ModelConfiguration(schema: oldSchema, url: storeURL)]
            )
            let oldContext = oldContainer.mainContext
            oldContext.insert(DailyStudyLog(dateKey: "2026-12-07", wordsReviewed: 5, xpEarned: 42))
            oldContext.insert(FavoriteItem(entryId: 1, lang: "tg", headword: "об", preview: "water"))
            try oldContext.save()
        }

        let newSchema = Schema([
            FavoriteItem.self,
            HistoryItem.self,
            FlashcardProgress.self,
            DailyStudyLog.self,
            WeeklyChallengeRecord.self,
            LeaderboardPeerEntry.self,
        ])
        let newContainer = try ModelContainer(
            for: newSchema,
            configurations: [ModelConfiguration(schema: newSchema, url: storeURL)]
        )
        let context = newContainer.mainContext

        // Pre-existing data survives the migration.
        let logs = try context.fetch(FetchDescriptor<DailyStudyLog>())
        XCTAssertEqual(logs.count, 1)
        XCTAssertEqual(logs.first?.dateKey, "2026-12-07")
        XCTAssertEqual(logs.first?.xpEarned, 42)
        let favorites = try context.fetch(FetchDescriptor<FavoriteItem>())
        XCTAssertEqual(favorites.count, 1)
        XCTAssertEqual(favorites.first?.headword, "об")

        // The new tables start empty and accept writes.
        XCTAssertTrue(try context.fetch(FetchDescriptor<WeeklyChallengeRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<LeaderboardPeerEntry>()).isEmpty)
        WeeklyChallengeStore.record(
            context, weekKey: "2026-W50", score: 700, accuracy: 80,
            streakDays: 1, weeklyXp: 10
        )
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<WeeklyChallengeRecord>()).count,
            1
        )
    }
}
