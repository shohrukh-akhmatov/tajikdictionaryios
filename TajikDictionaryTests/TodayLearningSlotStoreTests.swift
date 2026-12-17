import Foundation
import XCTest
@testable import TajikDictionary

final class TodayLearningSlotStoreTests: XCTestCase {
    private let key = TodayLearningSlot.Key(profileID: "a.b", fixtureID: "c")
    private let start = Date(timeIntervalSince1970: 1_000_000.125)

    @MainActor
    private func withDefaults(_ test: (UserDefaults) throws -> Void) throws {
        let suite = "TodayLearningSlotTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try test(defaults)
    }

    @MainActor
    func testRestartPreservesSubmissionAndResumesExactlyWhenDue() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.key.profileID }
            XCTAssertNil(store.restore(for: key, now: start))
            let blank = TodayLearningSlot(key: key)
            var slot = blank
            for id in ["a", "b", "c"] {
                slot.reduce(.answer(questionID: id, choice: 1), for: key, now: start)
            }
            slot.reduce(.submitAnswers, for: key, now: start)
            slot.reduce(.edit("original"), for: key, now: start)
            slot.reduce(.submit, for: key, now: start)
            slot.reduce(.selfCheck(.retry), for: key, now: start)
            slot.reduce(.edit("revision"), for: key, now: start)
            XCTAssertTrue(store.save(slot, for: key))

            let restarted = TodayLearningSlotStore(defaults: defaults) { self.key.profileID }
            let due = start.addingTimeInterval(604_800)
            XCTAssertEqual(restarted.restore(for: key, now: due.addingTimeInterval(-1)), slot)
            XCTAssertFalse(restarted.save(blank, for: key))
            let resumed = try XCTUnwrap(restarted.restore(for: key, now: due))
            XCTAssertEqual(resumed.step, .probe)
            XCTAssertEqual(resumed.first?.response, "original")
            XCTAssertEqual(resumed.dueAt, due)
        }
    }

    @MainActor
    func testProfileAndFixtureIsolation() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.key.profileID }
            let slot = TodayLearningSlot(key: key)
            XCTAssertTrue(store.save(slot, for: key))
            for other in [TodayLearningSlot.Key(profileID: "a", fixtureID: "b.c"),
                          .init(profileID: "other", fixtureID: "c"),
                          .init(profileID: "a.b", fixtureID: "other")] {
                XCTAssertNil(store.restore(for: other, now: start))
                XCTAssertFalse(store.save(slot, for: other))
                let otherStore = TodayLearningSlotStore(defaults: defaults) { other.profileID }
                XCTAssertTrue(otherStore.save(TodayLearningSlot(key: other), for: other))
            }
            XCTAssertEqual(store.restore(for: key, now: start), slot)
        }
    }

    @MainActor
    func testInvalidRecordsRemainUntouched() throws {
        try withDefaults { defaults in
            let store = TodayLearningSlotStore(defaults: defaults) { self.key.profileID }
            let slot = TodayLearningSlot(key: key)
            let name = "today_learning_slot.YS5i.Yw=="
            defaults.set(42, forKey: "unrelated")
            XCTAssertTrue(store.save(slot, for: key))
            let bytes = try XCTUnwrap(defaults.data(forKey: name))
            let json = String(decoding: bytes, as: UTF8.self)
            for invalid in ["{", json.replacingOccurrences(of: "a.b", with: "other"),
                            json.replacingOccurrences(of: "reading", with: "probe"),
                            json.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)] {
                let data = Data(invalid.utf8)
                defaults.set(data, forKey: name)
                XCTAssertNil(store.restore(for: key, now: start))
                XCTAssertFalse(store.save(slot, for: key))
                XCTAssertEqual(defaults.data(forKey: name), data)
                XCTAssertEqual(defaults.integer(forKey: "unrelated"), 42)
            }
        }
    }

    @MainActor
    func testRetainedStoreChecksCurrentProfileOnEveryAction() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let store = settings.todayLearningSlots
            let original = TodayLearningSlot.Key(profileID: settings.activeProfileId, fixtureID: "sample")
            let slot = TodayLearningSlot(key: original)
            XCTAssertTrue(store.save(slot, for: original))
            let next = try XCTUnwrap(settings.addProfile(name: "Sample", avatar: "", colorHex: ""))
            var stale = slot
            stale.reduce(.setMode(.localPlayback), for: original, now: start)
            XCTAssertNil(store.restore(for: original, now: start))
            XCTAssertFalse(store.save(stale, for: original))
            let current = TodayLearningSlot.Key(profileID: next.id, fixtureID: "sample")
            XCTAssertTrue(store.save(TodayLearningSlot(key: current), for: current))
            settings.switchProfile(to: original.profileID)
            XCTAssertEqual(store.restore(for: original, now: start), slot)
            XCTAssertNil(store.restore(for: current, now: start))
        }
    }

    @MainActor
    func testSuccessfulDeletionOnlyRemovesDeletedProfilesSlots() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let store = settings.todayLearningSlots
            let kept = TodayLearningSlot.Key(profileID: settings.activeProfileId, fixtureID: "one")
            let slot = TodayLearningSlot(key: kept)
            XCTAssertTrue(store.save(slot, for: kept))
            XCTAssertFalse(settings.deleteProfile(id: kept.profileID))
            XCTAssertEqual(store.restore(for: kept, now: start), slot)

            let removed = try XCTUnwrap(settings.addProfile(name: "Temporary", avatar: "", colorHex: ""))
            for fixture in ["one", "two"] {
                let id = TodayLearningSlot.Key(profileID: removed.id, fixtureID: fixture)
                XCTAssertTrue(store.save(TodayLearningSlot(key: id), for: id))
            }
            let firstScope = TodayFirstResponseScope(profileID: removed.id, candidateID: "cand-1", revision: "rev-1")
            XCTAssertEqual(
                store.commitFirstAttempt(text: "Temp answer", scope: firstScope, now: start),
                .committed(TodayFirstAttempt(text: "Temp answer", submittedAt: start))
            )

            let scope = "today_learning_slot." + Data(removed.id.utf8).base64EncodedString()
            let names = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(scope + ".") }
            XCTAssertEqual(names.count, 2)
            defaults.set(42, forKey: scope + "_preference")
            settings.switchProfile(to: kept.profileID)
            XCTAssertTrue(settings.deleteProfile(id: removed.id))
            for name in names {
                XCTAssertNil(defaults.object(forKey: name))
            }
            let firstPrefix = "today_first_response." + Data(removed.id.utf8).base64EncodedString() + "."
            XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(firstPrefix) }.isEmpty)
            XCTAssertEqual(defaults.integer(forKey: scope + "_preference"), 42)
            XCTAssertEqual(store.restore(for: kept, now: start), slot)
        }
    }
}
