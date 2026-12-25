import Foundation
import SQLite3
import XCTest
@testable import TajikDictionary

final class SearchQueryAdmissionTests: XCTestCase {
    func testDirectRepositoryRejectsBeforeAnyDictionaryQuery() async throws {
        // Empty synthetic SQLite file: a valid search would require tables.
        // Oversized input must throw the explicit admission error, not a SQL error.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        let opened = sqlite3_open(url.path, &db)
        if opened != SQLITE_OK {
            if let db { sqlite3_close(db) }
            XCTFail("Could not create isolated test database")
            return
        }
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        let repository = try DictionaryRepository(databaseURL: url)
        for text in [String(repeating: "a", count: 4001), String(repeating: "é", count: 2001),
                     String(repeating: " ", count: 4001)] {
            do {
                _ = try await repository.search(query: text, mode: .tjEn)
                XCTFail("Oversized direct search was admitted")
            } catch let error as DictionarySearchAdmissionError {
                XCTAssertEqual(error, .queryTooLong)
            }
        }
    }

    func testRawUTF8BudgetRejectsBeforeReceiptCopy() {
        XCTAssertTrue(SearchFrameReceipt.permitsQuery(String(repeating: "a", count: 4000)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: "a", count: 4001)))
        XCTAssertTrue(SearchFrameReceipt.permitsQuery(String(repeating: "é", count: 2000)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: "é", count: 2001)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: " ", count: 4001)))
        let activation = UUID()
        let receipt = SearchFrameReceipt(generation: UUID(), queryBytes: Data("word".utf8),
                                         mode: .tjEn, modeActivation: activation)
        XCTAssertFalse(receipt.matches(query: String(repeating: "a", count: 4001),
                                       mode: .tjEn, modeActivation: activation))
        XCTAssertTrue(receipt.matches(query: "word", mode: .tjEn, modeActivation: activation))
    }
}
