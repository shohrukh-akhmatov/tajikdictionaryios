import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class EarTrainerErrorAdmissionTests: XCTestCase {
    private func withSettings<T>(_ body: (SettingsStore) throws -> T) throws -> T {
        let name = "ear-event-fixture-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        return try body(SettingsStore(defaults: defaults))
    }

    private func store() throws -> ModelContainer {
        try ModelContainer(for: ErrorEventRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func record(_ settings: SettingsStore, context: ModelContext, authorize: () -> Bool = { true },
                        save: (ModelContext) throws -> Void = { try $0.save() }) -> SettingsStore.ErrorEventWriteOutcome {
        settings.recordErrorEvent(context: context, category: "pronunciation:fixture", source: "pronunciation_lab",
            itemId: "fixture", sessionId: "ear_trainer", expectedText: "ship", actualText: "sheep",
            now: Date(timeIntervalSinceReferenceDate: 12345), authorize: authorize, save: save)
    }

    func testEarAdmissionRequiresExactOriginalPhysicalOwnerAndForegroundQuestion() throws {
        let settingsIdentity = NSObject(), originalContext = NSObject(), otherContext = NSObject()
        let container = NSObject(), replacementContainer = NSObject()
        let activation = UUID(), session = UUID(), question = UUID(), visit = UUID()
        func origin(profile: String = "fixture", created: Int64 = 1, context: NSObject? = nil,
                    store: NSObject? = nil, epoch: UUID? = nil, practice: UUID? = nil) -> WordGameLaunchOrigin {
            let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settingsIdentity), profileID: profile,
                createdAtMs: created, kind: .adult, activation: epoch ?? activation,
                contextID: ObjectIdentifier(context ?? originalContext), containerID: ObjectIdentifier(store ?? container))
            return .init(owner: owner, practiceSessionID: practice ?? session, mode: .tjEn)
        }
        let exact = origin()
        func admit(_ observed: WordGameLaunchOrigin? = nil, mounted: Bool = true, foreground: Bool = true,
                   selected: Bool = true, currentVisit: UUID? = nil, visitPresent: Bool = true,
                   currentQuestion: UUID? = nil, targetIsA: Bool = true) -> EarQuestionScope? {
            EarQuestionScope.admit(visit: visitPresent ? (currentVisit ?? visit) : nil,
                question: currentQuestion ?? question, pairID: "fixture",
                targetIsA: targetIsA, owner: exact, observed: observed, mounted: mounted,
                foreground: foreground, earSelected: selected)
        }
        let rendered = try XCTUnwrap(admit(exact))
        XCTAssertNil(admit(nil))
        XCTAssertNil(admit(exact, mounted: false))
        XCTAssertNil(admit(exact, foreground: false))
        XCTAssertNil(admit(exact, selected: false))
        XCTAssertNil(admit(exact, visitPresent: false))
        for stale in [origin(profile: "other"), origin(created: 2), origin(context: otherContext),
                      origin(store: replacementContainer), origin(epoch: UUID()), origin(practice: UUID())] {
            XCTAssertNil(admit(stale))
        }
        XCTAssertNotEqual(rendered, admit(exact, currentVisit: UUID()))
        XCTAssertNotEqual(rendered, admit(exact, currentQuestion: UUID()))
        XCTAssertNotEqual(rendered, admit(exact, targetIsA: false))
        XCTAssertEqual(rendered, admit(exact))
    }

    func testExactWriteUsesIsolatedContextAndDoesNotPruneOlderHistory() throws {
        try withSettings { settings in
            let container = try store(), borrowed = ModelContext(container)
            borrowed.autosaveEnabled = false
            for index in 0..<501 {
                borrowed.insert(ErrorEventRecord(category: "grammar:older", source: "fixture",
                    itemId: "\(index)", sessionId: "previous", expectedText: "", actualText: "",
                    createdAt: Date(timeIntervalSinceReferenceDate: Double(index))))
            }
            try borrowed.save()
            let result = record(settings, context: borrowed, save: { writer in
                XCTAssertFalse(writer === borrowed)
                try writer.save()
            })
            XCTAssertEqual(result, .confirmed)
            XCTAssertFalse(borrowed.hasChanges)
            let reader = ModelContext(container)
            XCTAssertEqual(try reader.fetchCount(FetchDescriptor<ErrorEventRecord>()), 502)
            let query = FetchDescriptor<ErrorEventRecord>(predicate: #Predicate { $0.source == "pronunciation_lab" })
            let rows = try reader.fetch(query)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.expectedText, "ship")
            XCTAssertEqual(rows.first?.actualText, "sheep")
        }
    }

    func testEarRetentionUsesOnlyRemainingBudgetAndPreservesCurrentAfterClockRollback() throws {
        try withSettings { settings in
            let container = try store(), borrowed = ModelContext(container)
            borrowed.autosaveEnabled = false
            // Two unrelated rows, one sharing the source or session individually.
            borrowed.insert(ErrorEventRecord(id: "other-source", category: "grammar", source: "fixture",
                itemId: "other", sessionId: "ear_trainer", expectedText: "", actualText: ""))
            borrowed.insert(ErrorEventRecord(id: "other-session", category: "grammar", source: "pronunciation_lab",
                itemId: "other", sessionId: "other", expectedText: "", actualText: ""))
            for index in 0..<499 {
                borrowed.insert(ErrorEventRecord(id: String(format: "ear-%03d", index),
                    category: "pronunciation:fixture", source: "pronunciation_lab", itemId: "old",
                    sessionId: "ear_trainer", expectedText: "", actualText: "",
                    createdAt: Date(timeIntervalSinceReferenceDate: 20000)))
            }
            try borrowed.save()
            XCTAssertEqual(record(settings, context: borrowed), .confirmed)
            let reader = ModelContext(container)
            let rows = try reader.fetch(FetchDescriptor<ErrorEventRecord>())
            XCTAssertEqual(rows.count, 500)
            XCTAssertTrue(rows.contains { $0.id == "other-source" })
            XCTAssertTrue(rows.contains { $0.id == "other-session" })
            XCTAssertFalse(rows.contains { $0.id == "ear-000" })
            XCTAssertFalse(rows.contains { $0.id == "ear-001" })
            XCTAssertTrue(rows.contains { $0.id == "ear-002" })
            XCTAssertEqual(rows.filter { $0.source == "pronunciation_lab" && $0.sessionId == "ear_trainer" }.count, 498)
            XCTAssertEqual(rows.filter { $0.expectedText == "ship" && $0.actualText == "sheep" }.count, 1)
        }
    }

    func testLegacyUnrelatedHistoryRetainsOnlyCurrentEarEventAndFailedSaveRollsBack() throws {
        try withSettings { settings in
            let container = try store(), borrowed = ModelContext(container)
            borrowed.autosaveEnabled = false
            for index in 0..<501 {
                borrowed.insert(ErrorEventRecord(category: "grammar", source: "fixture",
                    itemId: "\(index)", sessionId: "previous", expectedText: "", actualText: ""))
            }
            for index in 0..<3 {
                borrowed.insert(ErrorEventRecord(id: "old-\(index)", category: "pronunciation:fixture",
                    source: "pronunciation_lab", itemId: "old", sessionId: "ear_trainer", expectedText: "", actualText: ""))
            }
            try borrowed.save()
            let fixtureError = NSError(domain: "Fixture", code: 2)
            XCTAssertEqual(record(settings, context: borrowed, save: { _ in throw fixtureError }), .unconfirmed)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ErrorEventRecord>()), 504)
            XCTAssertEqual(record(settings, context: borrowed), .confirmed)
            let reader = ModelContext(container)
            let all = try reader.fetch(FetchDescriptor<ErrorEventRecord>())
            XCTAssertEqual(all.count, 502)
            XCTAssertEqual(all.filter { $0.source == "fixture" }.count, 501)
            XCTAssertEqual(all.filter { $0.source == "pronunciation_lab" }.count, 1)
            XCTAssertTrue(all.contains { $0.expectedText == "ship" && $0.actualText == "sheep" })
            XCTAssertFalse(all.contains { $0.id.hasPrefix("old-") })
        }
    }

    func testDirtyBorrowedContextAndRevokedOwnerCannotWriteOrSaveOtherEdits() throws {
        try withSettings { settings in
            let container = try store(), dirty = ModelContext(container)
            dirty.autosaveEnabled = false
            dirty.insert(ErrorEventRecord(category: "pending", source: "fixture",
                itemId: "pending", sessionId: "pending", expectedText: "", actualText: ""))
            XCTAssertTrue(dirty.hasChanges)
            XCTAssertEqual(record(settings, context: dirty), .unavailable)
            XCTAssertTrue(dirty.hasChanges)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ErrorEventRecord>()), 0)

            let clean = ModelContext(container)
            XCTAssertEqual(record(settings, context: clean, authorize: { false }), .unavailable)
            var checks = 0
            XCTAssertEqual(record(settings, context: clean, authorize: { checks += 1; return checks < 3 }), .unavailable)
            XCTAssertFalse(clean.hasChanges)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ErrorEventRecord>()), 0)
        }
    }

    func testWriteFailureOrUnknownCommitNeverClaimsSuccessOrRetries() throws {
        try withSettings { settings in
            let container = try store(), borrowed = ModelContext(container)
            let fixtureError = NSError(domain: "Fixture", code: 1)
            XCTAssertEqual(record(settings, context: borrowed, save: { _ in throw fixtureError }), .unconfirmed)
            XCTAssertFalse(borrowed.hasChanges)
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ErrorEventRecord>()), 0)
            XCTAssertEqual(record(settings, context: borrowed, save: { writer in
                try writer.save()
                throw fixtureError
            }), .unconfirmed)
            // An ambiguous ACK may have committed. No retry or duplicate write.
            XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ErrorEventRecord>()), 1)
            XCTAssertFalse(borrowed.hasChanges)
        }
    }

    func testEarTabVisitIsStableAcrossRenderingAndRotatesOnReentry() throws {
        let settingsIdentity = NSObject(), context = NSObject(), container = NSObject()
        let exact = WordGameLaunchOrigin(owner: WordGameMountedOwner(
            settingsID: ObjectIdentifier(settingsIdentity), profileID: "fixture", createdAtMs: 1,
            kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container)), practiceSessionID: UUID(), mode: .tjEn)
        func reconcile(_ old: UUID?, owner: WordGameLaunchOrigin? = nil,
                       mounted: Bool = true, active: Bool = true, selected: Bool = true) -> UUID? {
            EarQuestionScope.reconciledVisit(old, owner: exact, observed: owner,
                mounted: mounted, foreground: active, earSelected: selected)
        }
        let visit = try XCTUnwrap(reconcile(nil, owner: exact))
        XCTAssertEqual(reconcile(visit, owner: exact), visit)
        XCTAssertEqual(reconcile(visit, owner: exact), visit)
        XCTAssertNil(reconcile(visit, owner: exact, mounted: false))
        XCTAssertNil(reconcile(visit, owner: exact, active: false))
        XCTAssertNil(reconcile(visit, owner: exact, selected: false))
        XCTAssertNil(reconcile(visit))
        let afterRetirement = try XCTUnwrap(reconcile(nil, owner: exact))
        XCTAssertNotEqual(afterRetirement, visit)
        XCTAssertNil(EarQuestionScope.reconciledVisit(nil, owner: nil, observed: exact,
            mounted: true, foreground: true, earSelected: true))
    }
}
