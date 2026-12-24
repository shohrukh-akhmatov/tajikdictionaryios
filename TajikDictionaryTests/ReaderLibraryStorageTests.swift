import SwiftData
import XCTest
@testable import TajikDictionary

@MainActor
final class ReaderLibraryStorageTests: XCTestCase {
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
