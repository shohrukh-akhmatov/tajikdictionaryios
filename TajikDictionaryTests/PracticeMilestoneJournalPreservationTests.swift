import Foundation
import XCTest
@testable import TajikDictionary

final class PracticeMilestoneJournalPreservationTests: XCTestCase {
    private let day = PracticeMilestones.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!

    private func receipt(_ id: String, item: Int64, owner: String = "guest",
                         date: Date? = nil, unaided: Bool = true) -> QualifiedPracticeReceipt {
        let date = date ?? day
        return .init(receiptID: id, activityKind: .wordGame, ownerID: owner, itemID: item, unaided: unaided,
                     completedAtEpochMs: PracticeMilestones.epochMilliseconds(date)!,
                     localDayKey: PracticeMilestones.localDayKey(date), isoWeekKey: PracticeMilestones.isoWeekKey(date))
    }

    func testStrictJournalRejectsDuplicateOrUnknownKeysAndForeignOrDuplicateRows() throws {
        let original = receipt("valid", item: 1)
        let data = try JSONEncoder().encode([original])
        XCTAssertEqual(PendingPracticeReceiptJournal.decode(data, ownerID: "guest")?.pending, [original])
        let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
        let duplicate = Data(raw.replacingOccurrences(of: "{", with: "{\"itemID\":1,", options: [], range: raw.startIndex..<raw.endIndex).utf8)
        XCTAssertFalse(FavoritesBackupImportPreflight.hasStrictJSONShape(duplicate, maxBytes: 32_768))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(duplicate, ownerID: "guest"))
        let unknown = Data(raw.replacingOccurrences(of: "{", with: "{\"unknown\":true,").utf8)
        XCTAssertNil(PendingPracticeReceiptJournal.decode(unknown, ownerID: "guest"))
        for lexeme in ["1.0", "1e0", "9223372036854775808", "true", "-0"] {
            let changed = raw.replacingOccurrences(of: "\"itemID\":1", with: "\"itemID\":\(lexeme)")
            XCTAssertNotEqual(changed, raw)
            XCTAssertNil(PendingPracticeReceiptJournal.decode(Data(changed.utf8), ownerID: "guest"))
        }
        // Syntax-only callers remain unchanged; Date-valued floating fields
        // in the milestone codec are intentionally not integer fields.
        let float = Data("{\"day\":1.25,\"itemID\":1.0}".utf8)
        XCTAssertTrue(FavoritesBackupImportPreflight.hasStrictJSONShape(float, maxBytes: 32_768))
        XCTAssertFalse(FavoritesBackupImportPreflight.hasStrictJSONShape(float, maxBytes: 32_768, canonicalIntegerFields: ["itemID"]))
        XCTAssertTrue(FavoritesBackupImportPreflight.hasStrictJSONShape(Data("{\"day\":1.25,\"itemID\":1}".utf8),
            maxBytes: 32_768, canonicalIntegerFields: ["itemID"]))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(Data("not-json".utf8), ownerID: "guest"))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(data, ownerID: "other"))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(try JSONEncoder().encode([original, original]), ownerID: "guest"))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(try JSONEncoder().encode([original, receipt("foreign", item: 2, owner: "other")]), ownerID: "guest"))
    }

    func testFullConflictingJournalNeverEvictsOrTreatsSameIDDifferentPayloadAsExact() {
        let rows = (1...PracticeMilestones.maxPendingReceipts).map { receipt("receipt-\($0)", item: Int64($0)) }
        let journal = PendingPracticeReceiptJournal(pending: rows)
        let full = journal.admit(receipt("next", item: 100), ownerID: "guest")
        XCTAssertEqual(full.disposition, .full)
        XCTAssertEqual(full.journal, journal)
        let duplicate = journal.admit(rows[0], ownerID: "guest")
        XCTAssertEqual(duplicate.disposition, .exactAlreadyPending)
        let conflict = journal.admit(receipt(rows[0].receiptID, item: 99), ownerID: "guest")
        XCTAssertEqual(conflict.disposition, .conflict)
        XCTAssertEqual(conflict.journal, journal)
        XCTAssertNil(journal.merged(with: [receipt(rows[0].receiptID, item: 99)], ownerID: "guest"))
        XCTAssertNil(journal.merged(with: [receipt("next", item: 100)], ownerID: "guest"))
    }

    func testHeldHistoricalFutureCollisionAndMarkerStayWhileOnlyPositiveReceiptConsumed() {
        var state = PracticeMilestones(day: PracticeMilestones.localDay(day), goal: 5)
        XCTAssertTrue(state.applyQualifiedReceipt(receipt("applied", item: 1), expectedOwnerID: "guest",
                                                  target: 5, observedAt: day))
        let positive = receipt("positive", item: 2, date: day.addingTimeInterval(1))
        let held = [
            receipt("old", item: 3, date: day.addingTimeInterval(-86_400)),
            receipt("future", item: 4, date: day.addingTimeInterval(30)),
            receipt("collision", item: 1, date: day.addingTimeInterval(2)),
            receipt("applied", item: 99, date: day.addingTimeInterval(2)),
        ]
        state.pendingReceipts = held + [positive]
        state.replayPendingReceipts(expectedOwnerID: "guest", target: 5, observedAt: day.addingTimeInterval(5))
        XCTAssertEqual(state.pendingReceipts, held)
        XCTAssertEqual(state.items, Set([1, 2]))
        XCTAssertEqual(state.appliedReceiptIDs, Set(["applied", "positive"]))
        XCTAssertFalse(state.isGrantActive(nowEpochMs: PracticeMilestones.epochMilliseconds(day)!))
    }

    func testExactASCIIJournalKeysRejectCanonicalUnicodeAliasesWithoutChangingOtherParserCallers() throws {
        let valid = receipt("valid", item: 1)
        let data = try JSONEncoder().encode([valid])
        let raw = try XCTUnwrap(String(data: data, encoding: .utf8))
        let alias = Data(raw.replacingOccurrences(of: "localDayKey", with: "localDayKey").utf8)
        XCTAssertTrue(FavoritesBackupImportPreflight.hasStrictJSONShape(alias, maxBytes: 32_768))
        XCTAssertFalse(FavoritesBackupImportPreflight.hasStrictJSONShape(alias, maxBytes: 32_768, requireASCIIKeys: true))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(alias, ownerID: "guest"))
        let pair = Data(raw.replacingOccurrences(of: "{", with: "{\"localDayKey\":\"2026-12-21\",").utf8)
        XCTAssertFalse(FavoritesBackupImportPreflight.hasStrictJSONShape(pair, maxBytes: 32_768, requireASCIIKeys: true))
        XCTAssertNil(PendingPracticeReceiptJournal.decode(pair, ownerID: "guest"))
    }

    func testOutOfRangeExpiryAndCountersCannotTrapOrGrantAndLegacySentinelRemainsValid() throws {
        var state = PracticeMilestones(day: PracticeMilestones.localDay(day), goal: 5)
        state.record(now: day, id: 1, unaided: true, target: 5)
        let nowMs = try XCTUnwrap(PracticeMilestones.epochMilliseconds(day))
        XCTAssertTrue(state.valid)
        XCTAssertEqual(state.until, .distantPast)
        XCTAssertFalse(state.isGrantActive(nowEpochMs: nowMs))
        state.until = Date(timeIntervalSince1970: -1)
        XCTAssertTrue(state.valid)
        XCTAssertFalse(state.isGrantActive(nowEpochMs: nowMs))
        state.until = day.addingTimeInterval(60)
        XCTAssertTrue(state.isGrantActive(nowEpochMs: nowMs))
        var oversized = state
        oversized.until = Date(timeIntervalSince1970: 1e300)
        XCTAssertFalse(oversized.valid)
        XCTAssertFalse(oversized.isGrantActive(nowEpochMs: nowMs))
        var corrupt = state
        corrupt.missedSessions = Int.max
        corrupt.missedDays = Int.max
        let before = corrupt
        corrupt.recordMissedPlannedSession(nowEpochMs: nowMs + 1)
        corrupt.observeCalendarDays(now: day.addingTimeInterval(86_400))
        corrupt.record(now: day.addingTimeInterval(86_400), id: 2, unaided: true, target: 5)
        XCTAssertEqual(corrupt, before)
        XCTAssertFalse(corrupt.valid)
        XCTAssertFalse(corrupt.isGrantActive(nowEpochMs: nowMs))
        state.missedSessions = 99
        state.missedDays = 3650
        state.recordMissedPlannedSession(nowEpochMs: nowMs + 1)
        state.observeCalendarDays(now: day.addingTimeInterval(86_400))
        XCTAssertEqual(state.missedSessions, 99)
        XCTAssertEqual(state.missedDays, 3650)
        state.record(now: day.addingTimeInterval(2 * 86_400), id: 2, unaided: true, target: 5)
        XCTAssertEqual(state.missedDays, 3650)
        XCTAssertNil(PracticeMilestones.epochMilliseconds(Date(timeIntervalSince1970: 1e300)))
    }

    @MainActor
    func testOversizedExpiryOrCountersRemainRawMalformedWithoutAdFreeStatusTrap() throws {
        let suite = "milestone-malformed-bounds-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profile = settings.activeProfile
        let key = "practice_milestones_v1_\(profile.createdAtMs)_\(Data(profile.id.utf8).base64EncodedString())"
        let pendingKey = "pending_\(key)"
        var state = PracticeMilestones(day: PracticeMilestones.localDay(day), goal: 5)
        state.record(now: day, id: 1, unaided: true, target: 5)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        for (field, value) in [("until", 1e300 as Any), ("missedSessions", Int.max as Any), ("missedDays", Int.max as Any)] {
            var malformed = original
            malformed[field] = value
            let raw = try JSONSerialization.data(withJSONObject: malformed)
            defaults.set(raw, forKey: key)
            defaults.removeObject(forKey: pendingKey)
            XCTAssertNil(settings.practiceMilestones)
            _ = settings.adsRemovedEffective // actual status reader must not trap
            let pending = receipt("next", item: 2, owner: profile.id)
            XCTAssertEqual(settings.recordQualifiedPracticeReceipt(pending, at: day, current: { true }), .malformed)
            XCTAssertEqual(defaults.data(forKey: key), raw)
            XCTAssertEqual(PendingPracticeReceiptJournal.decode(try XCTUnwrap(defaults.data(forKey: pendingKey)),
                                                                ownerID: profile.id)?.pending, [pending])
        }
    }

    @MainActor
    func testMalformedPendingBytesAndMalformedMilestoneArePreserved() throws {
        let suite = "milestone-hold-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profile = settings.activeProfile
        let key = "practice_milestones_v1_\(profile.createdAtMs)_\(Data(profile.id.utf8).base64EncodedString())"
        let pendingKey = "pending_\(key)"
        let malformed = Data("[{\"receiptID\":\"x\",\"receiptID\":\"y\"}]".utf8)
        let valid = receipt("valid", item: 1, owner: profile.id)
        defaults.set(malformed, forKey: pendingKey)
        XCTAssertEqual(settings.recordQualifiedPracticeReceipt(valid, at: day, current: { true }), .malformed)
        XCTAssertEqual(defaults.data(forKey: pendingKey), malformed)
        XCTAssertNil(defaults.object(forKey: key))
        defaults.removeObject(forKey: pendingKey)
        let prior = Data("{\"unknown\":true}".utf8)
        defaults.set(prior, forKey: key)
        XCTAssertEqual(settings.recordQualifiedPracticeReceipt(valid, at: day, current: { true }), .malformed)
        XCTAssertEqual(defaults.data(forKey: key), prior)
        let retained = try XCTUnwrap(defaults.data(forKey: pendingKey))
        XCTAssertEqual(PendingPracticeReceiptJournal.decode(retained, ownerID: profile.id)?.pending, [valid])
        XCTAssertEqual(settings.replayPendingPracticeReceipts(at: day, current: { true }), .malformed)
        XCTAssertEqual(defaults.data(forKey: pendingKey), retained)
    }

    @MainActor
    func testExactProjectionRemovesOnlyAppliedRowsAndLegacyConflictIsNeverRewritten() throws {
        let suite = "milestone-replay-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        let profile = settings.activeProfile
        let key = "practice_milestones_v1_\(profile.createdAtMs)_\(Data(profile.id.utf8).base64EncodedString())"
        let pendingKey = "pending_\(key)"
        let old = receipt("old", item: 7, owner: profile.id, date: day.addingTimeInterval(-86_400))
        let valid = receipt("valid", item: 1, owner: profile.id)
        let original = try XCTUnwrap(PendingPracticeReceiptJournal(pending: [old, valid]).encoded(ownerID: profile.id))
        defaults.set(original, forKey: pendingKey)
        XCTAssertEqual(settings.replayPendingPracticeReceipts(at: day, current: { false }), .held)
        XCTAssertEqual(defaults.data(forKey: pendingKey), original)
        XCTAssertEqual(settings.replayPendingPracticeReceipts(at: day, current: { true }), .confirmedLocal)
        let retained = try XCTUnwrap(defaults.data(forKey: pendingKey))
        XCTAssertEqual(PendingPracticeReceiptJournal.decode(retained, ownerID: profile.id)?.pending, [old])
        XCTAssertEqual(settings.practiceMilestones?.items, Set([1]))
        XCTAssertEqual(settings.practiceMilestones?.appliedReceiptIDs, Set(["valid"]))
        XCTAssertEqual(settings.replayPendingPracticeReceipts(at: day, current: { true }), .held)
        XCTAssertEqual(defaults.data(forKey: pendingKey), retained)

        var state = try XCTUnwrap(settings.practiceMilestones)
        state.pendingReceipts = [receipt("old", item: 99, owner: profile.id)]
        let conflict = try JSONEncoder().encode(state)
        defaults.set(conflict, forKey: key)
        XCTAssertEqual(settings.replayPendingPracticeReceipts(at: day, current: { true }), .held)
        XCTAssertEqual(defaults.data(forKey: key), conflict)
        XCTAssertEqual(defaults.data(forKey: pendingKey), retained)
    }
}
