import Foundation
import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class ReaderLibraryStorageTests: XCTestCase {
    func testPagePlanClampsRequestedOffsetAndRetainsNavigationForFailedPage() throws {
        let first = try XCTUnwrap(ReaderLibraryPagePlan(count: 26, requestedOffset: 0))
        XCTAssertEqual(first.expectedRows, 12)
        XCTAssertNil(first.previous)
        XCTAssertEqual(first.next, 12)
        let middle = try XCTUnwrap(ReaderLibraryPagePlan(count: 26, requestedOffset: 12))
        // Navigation depends on admitted scalar count, not the row fetch result.
        let failed = ReaderLibraryPageRead(plan: middle, rows: nil)
        XCTAssertEqual(failed.plan?.previous, 0)
        XCTAssertEqual(failed.plan?.next, 24)
        let last = try XCTUnwrap(ReaderLibraryPagePlan(count: 25, requestedOffset: Int.max))
        XCTAssertEqual(last.offset, 24)
        XCTAssertEqual(last.expectedRows, 1)
        XCTAssertNil(last.next)
        XCTAssertEqual(ReaderLibraryPagePlan(count: 0, requestedOffset: 24)?.offset, 0)
        XCTAssertNil(ReaderLibraryPagePlan(count: -1, requestedOffset: 0))
    }

    func testActualPagedReadsStableTiesAndExactBodyWithoutDeletingOtherPages() throws {
        let container = try ModelContainer(for: ReaderDocumentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(container)
        let date = Date(timeIntervalSinceReferenceDate: 100)
        for index in (0..<26).reversed() {
            writer.insert(ReaderDocumentRecord(id: String(format: "doc-%02d", index),
                title: "same title", format: "txt", bodyText: "full body \(index)", updatedAt: date))
        }
        try writer.save()
        func readPage(_ offset: Int) throws -> [ReaderLibraryRowSnapshot] {
            let read = try XCTUnwrap(ReaderLibraryStorage.page(in: container, requestedOffset: offset) { true })
            return try XCTUnwrap(read.rows)
        }
        let first = try readPage(0), second = try readPage(12), third = try readPage(24)
        XCTAssertEqual((first + second + third).map(\.id), (0..<26).map { String(format: "doc-%02d", $0) })
        XCTAssertEqual(first.count, 12)
        XCTAssertEqual(second.count, 12)
        XCTAssertEqual(third.count, 2)
        XCTAssertEqual(try ReaderLibraryStorage.read(try XCTUnwrap(second.first), in: container) { true }, "full body 12")
        XCTAssertNil(ReaderLibraryStorage.page(in: container, requestedOffset: 0) { false })
        let stale = try XCTUnwrap(third.last)
        try ReaderLibraryStorage.delete(stale, in: container) { true }
        XCTAssertThrowsError(try ReaderLibraryStorage.read(stale, in: container) { true })
        let clamped = try XCTUnwrap(ReaderLibraryStorage.page(in: container, requestedOffset: 36) { true })
        XCTAssertEqual(clamped.plan?.offset, 24)
        XCTAssertEqual(clamped.rows?.map(\.id), ["doc-24"])
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ReaderDocumentRecord>()), 25)
    }

    func testExactRowOwnerAndContainerAreRequiredForReadAndDelete() throws {
        let first = try ModelContainer(for: ReaderDocumentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let other = try ModelContainer(for: ReaderDocumentRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let writer = ModelContext(first), otherWriter = ModelContext(other)
        let row = ReaderDocumentRecord(id: "same", title: "title", format: "txt", bodyText: "synthetic")
        writer.insert(row)
        try writer.save()
        otherWriter.insert(ReaderDocumentRecord(id: "same", title: "title", format: "txt", bodyText: "other learner"))
        try otherWriter.save()
        let original = ReaderLibraryRowSnapshot(row)
        XCTAssertEqual(try ReaderLibraryStorage.read(original, in: first) { true }, "synthetic")
        XCTAssertThrowsError(try ReaderLibraryStorage.read(original, in: first) { false })
        XCTAssertThrowsError(try ReaderLibraryStorage.delete(original, in: other) { true })
        XCTAssertThrowsError(try ReaderLibraryStorage.delete(original, in: first) { false })
        row.bodyText = "changed"
        try writer.save()
        XCTAssertThrowsError(try ReaderLibraryStorage.delete(original, in: first) { true })
        let changed = ReaderLibraryRowSnapshot(row)
        XCTAssertEqual(try ReaderLibraryStorage.read(changed, in: first) { true }, "changed")
        try ReaderLibraryStorage.delete(changed, in: first) { true }
        let reader = ModelContext(first)
        XCTAssertTrue(try reader.fetch(FetchDescriptor<ReaderDocumentRecord>()).isEmpty)
        let otherReader = ModelContext(other)
        XCTAssertEqual(try otherReader.fetch(FetchDescriptor<ReaderDocumentRecord>()).first?.bodyText, "other learner")
    }
}
