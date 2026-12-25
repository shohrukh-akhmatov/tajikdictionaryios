import Foundation
import SQLite3
import XCTest
@testable import TajikDictionary

final class FuzzySearchPreviewModeTests: XCTestCase {
    func testFuzzyPreviewUsesEachSelectedPairInBothDirections() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            XCTFail("Could not create isolated search fixture")
            return
        }
        let sql = """
        CREATE TABLE entries(id INTEGER PRIMARY KEY, lang TEXT, headword TEXT, pos TEXT,
            search_key TEXT, frequency INTEGER);
        CREATE TABLE translations(id INTEGER PRIMARY KEY, from_id INTEGER, to_id INTEGER, position INTEGER);
        INSERT INTO entries VALUES
            (1,'en','amber','n','amber',100),
            (2,'uz','qalam','n','qalam',90),
            (3,'ru','маркер','n','маркер',80),
            (4,'tg','нишона','n','нишона',70);
        INSERT INTO translations VALUES
            (1,1,2,0),(2,1,3,0),(3,1,4,0),(4,2,1,0),(5,2,4,0);
        """
        let rc = sqlite3_exec(db, sql, nil, nil, nil)
        XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
        XCTAssertEqual(rc, SQLITE_OK)
        guard rc == SQLITE_OK else { return }
        let repository = try DictionaryRepository(databaseURL: url)
        let uzbek = try await repository.search(query: "ambr", mode: .uzEn)
        XCTAssertEqual(uzbek.matchType, .fuzzy)
        XCTAssertEqual(uzbek.results.first { $0.id == 1 }?.preview, "qalam")
        let russian = try await repository.search(query: "ambr", mode: .ruEn)
        XCTAssertEqual(russian.matchType, .fuzzy)
        XCTAssertEqual(russian.results.first { $0.id == 1 }?.preview, "маркер")
        let english = try await repository.search(query: "qalxm", mode: .uzEn)
        XCTAssertEqual(english.matchType, .fuzzy)
        XCTAssertEqual(english.results.first { $0.id == 2 }?.preview, "amber")
    }
}
