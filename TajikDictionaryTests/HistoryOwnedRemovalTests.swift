import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class HistoryOwnedRemovalTests: XCTestCase {
    private func store() throws -> ModelContainer {
        try ModelContainer(for: HistoryItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func insert(_ id: Int64, in context: ModelContext, count: Int = 1) throws {
        context.insert(HistoryItem(entryId: id, lang: "en", headword: "synthetic",
            preview: "fixture", viewedAt: Date(timeIntervalSinceReferenceDate: 100), lookupCount: count))
        try context.save()
    }

    private func snapshot(_ container: ModelContainer) throws -> [HistoryRemovalSnapshot] {
        // Keep the context alive until copying its persistent row identities.
        let reader = ModelContext(container)
        return try XCTUnwrap(HistoryRemovalSnapshot.capture(reader.fetch(FetchDescriptor<HistoryItem>())))
    }

    func testDisplayQueryKeepsFullHistoryAtCapAndDetectsOverflowWithoutPruning() throws {
        let container = try store(), writer = ModelContext(container)
        writer.autosaveEnabled = false
        let cap = HistoryItem.maxItems
        func append(_ index: Int) {
            writer.insert(HistoryItem(entryId: Int64(index), lang: "en", headword: "synthetic",
                preview: "fixture", viewedAt: Date(timeIntervalSinceReferenceDate: Double(index)), lookupCount: 1))
        }
        for index in 1...cap { append(index) }
        try writer.save()

        let descriptor = HistoryRemovalSnapshot.displayFetchDescriptor()
        XCTAssertEqual(descriptor.fetchLimit, cap + 1)
        let reader = ModelContext(container)
        let complete = try reader.fetch(descriptor)
        XCTAssertEqual(complete.count, cap)
        XCTAssertNotNil(HistoryRemovalSnapshot.capture(complete))
        XCTAssertEqual(complete.first?.entryId, Int64(cap))

        append(cap + 1)
        append(cap + 2)
        try writer.save()
        let after = ModelContext(container)
        let overflow = try after.fetch(descriptor)
        XCTAssertEqual(overflow.count, cap + 1)
        XCTAssertEqual(overflow.first?.entryId, Int64(cap + 2))
        XCTAssertNil(HistoryRemovalSnapshot.capture(overflow))
        XCTAssertEqual(try after.fetchCount(FetchDescriptor<HistoryItem>()), cap + 2)
    }

    func testDisplayQueryOrderByDateThenEntryIDAtOverflowBoundary() throws {
        let container = try store(), writer = ModelContext(container)
        writer.autosaveEnabled = false
        let cap = HistoryItem.maxItems
        // Reverse insertion order must not change equal-date presentation or
        // the 201st overflow witness. One newer row must still sort first.
        for index in stride(from: cap + 2, through: 1, by: -1) {
            writer.insert(HistoryItem(entryId: Int64(index), lang: "en", headword: "synthetic",
                preview: "fixture", viewedAt: Date(timeIntervalSinceReferenceDate: index == cap + 2 ? 200 : 100),
                lookupCount: 1))
        }
        try writer.save()
        let reader = ModelContext(container)
        let rows = try reader.fetch(HistoryRemovalSnapshot.displayFetchDescriptor())
        XCTAssertEqual(rows.map(\.entryId), [Int64(cap + 2)] + (1...cap).map { Int64($0) })
        XCTAssertNil(HistoryRemovalSnapshot.capture(rows))
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<HistoryItem>()), cap + 2)
    }

    func testSingleDeleteConfirmsReadbackWithoutRemovingOtherRow() throws {
        let container = try store(), context = ModelContext(container)
        try insert(1, in: context)
        try insert(2, in: context)
        let original = try snapshot(container)
        let expected = try XCTUnwrap(original.first)
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove([expected], all: false, in: container,
            authorize: { true }, renderedCurrent: { true }), .confirmed)
        XCTAssertEqual(try snapshot(container), Array(original.dropFirst()))
    }

    func testChangedRowAndReplacementWithSameEntryIDCannotUseOldDelete() throws {
        let container = try store(), first = ModelContext(container)
        try insert(7, in: first)
        let old = try snapshot(container)
        let editor = ModelContext(container)
        let row = try XCTUnwrap(editor.fetch(FetchDescriptor<HistoryItem>()).first)
        row.lookupCount = 2
        try editor.save()
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(old, all: false, in: container,
            authorize: { true }, renderedCurrent: { true }), .unavailable)
        let changed = try snapshot(container)
        XCTAssertEqual(changed.first?.lookupCount, 2)
        editor.delete(row)
        try editor.save()
        try insert(7, in: editor, count: 1)
        let replacement = try snapshot(container)
        XCTAssertNotEqual(replacement.first?.persistentID, old.first?.persistentID)
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(old, all: false, in: container,
            authorize: { true }, renderedCurrent: { true }), .unavailable)
        XCTAssertEqual(try snapshot(container), replacement)
    }

    func testClearRequiresExactWholeSnapshotNotTheLaterHistory() throws {
        let container = try store(), context = ModelContext(container)
        try insert(1, in: context)
        let old = try snapshot(container)
        try insert(2, in: context)
        let current = try snapshot(container)
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(old, all: true, in: container,
            authorize: { true }, renderedCurrent: { true }), .unavailable)
        XCTAssertEqual(try snapshot(container), current)
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(current, all: true, in: container,
            authorize: { true }, renderedCurrent: { true }), .confirmed)
        XCTAssertTrue(try snapshot(container).isEmpty)
    }

    func testStaleRenderAndRevocationBeforeSavePreserveRows() throws {
        let container = try store(), context = ModelContext(container)
        try insert(11, in: context)
        let original = try snapshot(container)
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(original, all: true, in: container,
            authorize: { true }, renderedCurrent: { false }), .unavailable)
        var checks = 0
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(original, all: true, in: container,
            authorize: { checks += 1; return checks < 3 }, renderedCurrent: { true }), .unavailable)
        XCTAssertEqual(try snapshot(container), original)
    }

    func testPostSaveRevocationDoesNotClaimSuccessOrRequireOldRenderedRows() throws {
        let container = try store(), context = ModelContext(container)
        try insert(12, in: context)
        let original = try snapshot(container)
        var checks = 0
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(original, all: false, in: container,
            authorize: { checks += 1; return checks < 4 }, renderedCurrent: { true }), .unconfirmed)
        // An ambiguous completion may have committed; no blind repeat.
        XCTAssertTrue(try snapshot(container).isEmpty)
        try insert(13, in: context)
        let second = try snapshot(container)
        var renderChecks = 0
        XCTAssertEqual(HistoryOwnedRemovalWriter.remove(second, all: false, in: container,
            authorize: { true }, renderedCurrent: { renderChecks += 1; return renderChecks <= 3 }), .confirmed)
        XCTAssertEqual(renderChecks, 3)
        XCTAssertTrue(try snapshot(container).isEmpty)
    }
}
