import Foundation
import XCTest
import UserNotifications
@testable import TajikDictionary

final class AmbientNotificationScheduleTests: XCTestCase {
    private func calendar(_ zone: String = "Asia/Dushanbe") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0,
                      calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testDailyPlanIsBoundedAndPreservesLocalRoutineAcrossSevenDays() {
        let c = calendar()
        let now = date(2026, 12, 23, 7, calendar: c)
        let dates = AmbientLessonSchedulePlan.dates(now: now, calendar: c, hour: 8, minute: 30, intervalDays: 1)
        XCTAssertEqual(dates.count, 7)
        XCTAssertEqual(dates.first, date(2026, 12, 23, 8, 30, calendar: c))
        XCTAssertEqual(dates.last, date(2026, 12, 29, 8, 30, calendar: c))
        XCTAssertTrue(dates.allSatisfy { $0 > now && c.component(.hour, from: $0) == 8 })
    }

    func testEngagementCopyUsesStableCivilDateAndRestrictedLearnerFallback() {
        for zone in ["Asia/Dushanbe", "America/New_York", "Pacific/Auckland"] {
            let c = calendar(zone)
            let reference = date(2001, 1, 1, 8, calendar: c)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: reference, calendar: c, adult: true), .vocabulary)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2001, 1, 2, 8, calendar: c), calendar: c, adult: true), .lesson)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2001, 1, 3, 8, calendar: c), calendar: c, adult: true), .botPractice)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2000, 12, 31, 8, calendar: c), calendar: c, adult: true), .botPractice)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2001, 1, 3, 8, calendar: c), calendar: c, adult: false), .vocabulary)
            XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2001, 1, 3, 20, calendar: c), calendar: c, adult: true), .botPractice)
            let now = date(2027, 3, 13, 7, calendar: c)
            let dates = AmbientLessonSchedulePlan.dates(now: now, calendar: c, hour: 20, minute: 0, intervalDays: 1)
            XCTAssertEqual(Set(dates.map { c.startOfDay(for: $0) }).count, dates.count)
            XCTAssertTrue(dates.allSatisfy { $0 > now && !ZeroWillpowerEngine.isQuietHour(c.component(.hour, from: $0)) })
        }
    }

    func testEngagementCivilOrdinalIgnoresHistoricallySkippedDate() {
        let c = calendar("Pacific/Apia")
        XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2011, 12, 29, 12, calendar: c), calendar: c, adult: true), .vocabulary)
        XCTAssertEqual(AmbientLessonSchedulePlan.engagementPrompt(for: date(2011, 12, 31, 12, calendar: c), calendar: c, adult: true), .botPractice)
    }

    func testCadencesAreStableAcrossRescheduleAndWeeklyHasOneReminder() {
        let c = calendar()
        let start = date(2026, 12, 23, 7, calendar: c)
        let tomorrow = date(2026, 12, 24, 7, calendar: c)
        let a = AmbientLessonSchedulePlan.dates(now: start, calendar: c, hour: 13, minute: 0, intervalDays: 2)
        let b = AmbientLessonSchedulePlan.dates(now: tomorrow, calendar: c, hour: 13, minute: 0, intervalDays: 2)
        XCTAssertTrue((3...4).contains(a.count))
        XCTAssertEqual(a.filter { $0 >= tomorrow }, b.filter { $0 <= a.last! })
        let weekly = AmbientLessonSchedulePlan.dates(now: start, calendar: c, hour: 20, minute: 0, intervalDays: 7)
        XCTAssertEqual(weekly.count, 1)
        XCTAssertEqual(c.component(.hour, from: weekly[0]), 20)
    }

    func testQuietHoursAndDaylightSavingKeepLocalTimeSafe() {
        let c = calendar("America/New_York")
        let now = date(2027, 3, 13, 7, calendar: c)
        for requested in [2, 23] {
            let dates = AmbientLessonSchedulePlan.dates(now: now, calendar: c, hour: requested, minute: 0, intervalDays: 1)
            XCTAssertEqual(dates.count, 7)
            XCTAssertTrue(dates.allSatisfy { c.component(.hour, from: $0) == 9 })
            XCTAssertTrue(dates.allSatisfy { !ZeroWillpowerEngine.isQuietHour(c.component(.hour, from: $0)) })
        }
        XCTAssertTrue(AmbientLessonSchedulePlan.dates(now: now, calendar: c, hour: 8, minute: 30, intervalDays: 3).isEmpty)
    }

    func testOwnedRequestIDsAndGenerationFenceAreExact() {
        var state = AmbientLessonGeneration()
        let old = state.begin()
        let ids = AmbientLessonSchedulePlan.identifiers(generation: old, count: 7)
        XCTAssertEqual(Set(ids).count, 7)
        XCTAssertTrue(ids.allSatisfy(AmbientLessonSchedulePlan.owns))
        XCTAssertTrue(AmbientLessonSchedulePlan.owns(AmbientLessonSchedulePlan.legacyRequestId))
        XCTAssertFalse(AmbientLessonSchedulePlan.owns("zabonomuz_trial_end_reminder"))
        XCTAssertFalse(AmbientLessonSchedulePlan.owns(ids[0] + ".other"))
        XCTAssertFalse(AmbientLessonSchedulePlan.owns(String(ids[0].dropLast()) + "7"))
        XCTAssertFalse(AmbientLessonSchedulePlan.owns(String(ids[0].dropLast()) + "00"))
        XCTAssertTrue(AmbientLessonSchedulePlan.identifiers(generation: old, count: 8).isEmpty)
        let newer = state.begin()
        XCTAssertFalse(state.matches(old))
        XCTAssertTrue(state.matches(newer))
        XCTAssertTrue(Set(ids).isDisjoint(with: AmbientLessonSchedulePlan.identifiers(generation: newer, count: 7)))
    }

    func testScheduleDoesNotAuthorizeUndeterminedOrDeniedPermission() {
        XCTAssertFalse(AmbientLessonSchedulePlan.authorizationAllowsSchedule(.notDetermined))
        XCTAssertFalse(AmbientLessonSchedulePlan.authorizationAllowsSchedule(.denied))
        XCTAssertTrue(AmbientLessonSchedulePlan.authorizationAllowsSchedule(.authorized))
        XCTAssertTrue(AmbientLessonSchedulePlan.authorizationAllowsSchedule(.provisional))
    }

    func testOutstandingPermissionDoesNotAuthorizeAfterOffOrMoveToSuccessor() throws {
        var gate = AmbientReminderPermissionGate<String>()
        let first = try XCTUnwrap(gate.begin(rendered: "owner-A-visit-1", current: "owner-A-visit-1", foreground: true))
        XCTAssertTrue(gate.permits(first, current: first.scope, foreground: true))
        gate.retire()
        XCTAssertFalse(gate.permits(first, current: first.scope, foreground: true))
        XCTAssertNil(gate.begin(rendered: "owner-A-visit-2", current: "owner-A-visit-2", foreground: true))
        XCTAssertFalse(gate.finish(first, current: first.scope, foreground: true, granted: true))
        let second = try XCTUnwrap(gate.begin(rendered: "owner-A-visit-2", current: "owner-A-visit-2", foreground: true))
        XCTAssertFalse(gate.finish(first, current: first.scope, foreground: true, granted: true))
        XCTAssertTrue(gate.permits(second, current: second.scope, foreground: true))
        XCTAssertTrue(gate.finish(second, current: second.scope, foreground: true, granted: true))
        XCTAssertNil(gate.outstanding)
    }

    func testPermissionAdmissionRejectsOwnerABAAndForegroundLoss() throws {
        var gate = AmbientReminderPermissionGate<String>()
        XCTAssertNil(gate.begin(rendered: nil, current: nil, foreground: true))
        XCTAssertNil(gate.begin(rendered: "A1", current: "B", foreground: true))
        XCTAssertNil(gate.begin(rendered: "A1", current: "A1", foreground: false))
        let request = try XCTUnwrap(gate.begin(rendered: "A1", current: "A1", foreground: true))
        XCTAssertFalse(gate.permits(request, current: "A2", foreground: true))
        XCTAssertFalse(gate.permits(request, current: "A1", foreground: false))
        gate.retire() // Scene loss is irreversible for this exact request.
        XCTAssertFalse(gate.finish(request, current: "A1", foreground: true, granted: true))
        let denied = try XCTUnwrap(gate.begin(rendered: "A2", current: "A2", foreground: true))
        XCTAssertFalse(gate.finish(denied, current: "A2", foreground: true, granted: false))
    }

    @MainActor
    func testActualScheduleAuthorityCancelsMissingRepositoryDisabledOwnerAndPreferenceChanges() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "fixture",
                                       createdAtMs: 1, kind: .adult, activation: UUID(),
                                       contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let revision = UUID(), visit = UUID()
        let prefs = AmbientReminderPreferences(revision: revision, enabled: true, anchor: .evening,
                                              cadence: .daily, lockScreenPrivate: true)
        let full = AmbientReminderScheduleAuthority(preferences: prefs, owner: owner,
                                                    repository: ObjectIdentifier(repository), rootVisit: visit, language: .english)
        let noRepo = AmbientReminderScheduleAuthority(preferences: prefs, owner: owner,
                                                      repository: nil, rootVisit: visit, language: .english)
        let noOwner = AmbientReminderScheduleAuthority(preferences: prefs, owner: nil,
                                                       repository: full.repository, rootVisit: visit, language: .english)
        let disabled = AmbientReminderPreferences(revision: UUID(), enabled: false, anchor: .evening,
                                                 cadence: .daily, lockScreenPrivate: true)
        let off = AmbientReminderScheduleAuthority(preferences: disabled, owner: owner,
                                                  repository: nil, rootVisit: visit, language: .english)
        XCTAssertTrue(full.eligible)
        XCTAssertTrue(AmbientReminderForeground.permits(sceneActive: true, applicationActive: true,
            sceneCount: 1, foregroundScene: true, keyWindowCount: 1))
        XCTAssertFalse(AmbientReminderForeground.permits(sceneActive: true, applicationActive: true,
            sceneCount: 2, foregroundScene: true, keyWindowCount: 1))
        XCTAssertFalse(AmbientReminderForeground.permits(sceneActive: true, applicationActive: true,
            sceneCount: 1, foregroundScene: true, keyWindowCount: 0))
        for invalid in [noRepo, noOwner, off] {
            XCTAssertFalse(invalid.eligible)
            XCTAssertEqual(AmbientReminderScheduleDisposition.choose(eligible: invalid.eligible,
                            foreground: false, sameStableAuthority: true), .cancel)
            XCTAssertEqual(AmbientReminderScheduleDisposition.choose(eligible: invalid.eligible,
                            foreground: true, sameStableAuthority: false), .cancel)
        }
        XCTAssertEqual(AmbientReminderScheduleDisposition.choose(eligible: full.eligible,
                        foreground: false, sameStableAuthority: true), .preserve)
        let changed = AmbientReminderPreferences(revision: UUID(), enabled: true, anchor: prefs.anchor,
                                                 cadence: .everyTwoDays, lockScreenPrivate: true)
        XCTAssertNotEqual(full.preferences, changed)
        XCTAssertEqual(AmbientReminderScheduleDisposition.choose(eligible: full.eligible,
                        foreground: false, sameStableAuthority: full.preferences == changed), .cancel)
        XCTAssertEqual(AmbientReminderScheduleDisposition.choose(eligible: full.eligible,
                        foreground: true, sameStableAuthority: true), .replace)
        XCTAssertNotEqual(AmbientReminderTaskKey(authority: full, foreground: true, foregroundRevision: UUID()),
                          AmbientReminderTaskKey(authority: full, foreground: true, foregroundRevision: UUID()))
    }

    @MainActor
    func testActualPreferenceOffDrainAndFreshOnUseOnlyExplicitAcknowledgment() throws {
        let suite = "AmbientReminderFixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousLanguage = AppLanguage.current
        defer {
            defaults.removePersistentDomain(forName: suite)
            AppLanguage.current = previousLanguage
        }
        let pristine = PreOpenStorageInventory(classification: .pristine, scannedAt: Date(timeIntervalSince1970: 1),
            appSupportPath: nil, documentsPath: nil, backupPaths: [], legacyStores: [],
            sidecars: [], orphanSidecars: [], opaqueLegacyBackupFiles: [], qualifiedBackupFiles: [],
            freshRegistrationMarkers: [], ambiguousEntries: [], unreadablePaths: [])
        let settings = SettingsStore(defaults: defaults, preOpenInventory: pristine)
        let visit = UUID(), context = NSObject(), container = NSObject()
        func scope() -> AmbientReminderPermissionScope {
            let profile = settings.activeProfile
            return .init(owner: .init(settingsID: ObjectIdentifier(settings), profileID: profile.id,
                createdAtMs: profile.createdAtMs, kind: profile.kind, activation: settings.savedWordActivation,
                contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
                visit: visit, localeRevision: visit, preferenceRevision: settings.reminderPreferenceRevision)
        }
        XCTAssertFalse(settings.notificationsEnabled)
        let oldScope = scope()
        let first = try XCTUnwrap(settings.beginReminderPermission(rendered: oldScope, current: oldScope, foreground: true))
        settings.disableReminderExplicitly()
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertFalse(defaults.bool(forKey: "notifications_enabled_v2"))
        XCTAssertFalse(settings.permitsReminderPermission(first, current: scope(), foreground: true))
        XCTAssertNil(settings.beginReminderPermission(rendered: scope(), current: scope(), foreground: true))
        settings.finishReminderPermission(first, current: scope(), foreground: true, granted: true)
        XCTAssertFalse(settings.notificationsEnabled)
        let next = scope()
        let second = try XCTUnwrap(settings.beginReminderPermission(rendered: next, current: next, foreground: true))
        settings.finishReminderPermission(second, current: next, foreground: true, granted: false)
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertTrue(settings.reminderPermissionUnconfirmed)
        let third = try XCTUnwrap(settings.beginReminderPermission(rendered: scope(), current: scope(), foreground: true))
        settings.finishReminderPermission(third, current: scope(), foreground: true, granted: true)
        XCTAssertTrue(settings.notificationsEnabled)
        XCTAssertTrue(defaults.bool(forKey: "notifications_enabled_v2"))
        let prior = settings.reminderPreferences
        settings.notificationCadence = .everyTwoDays
        XCTAssertNotEqual(prior, settings.reminderPreferences)
        settings.disableReminderForUnavailablePermission(expected: prior)
        XCTAssertTrue(settings.notificationsEnabled)
        settings.disableReminderForUnavailablePermission(expected: settings.reminderPreferences)
        XCTAssertFalse(settings.notificationsEnabled)
        XCTAssertTrue(settings.reminderPermissionUnconfirmed)
    }
}
