import Foundation
import SQLite3
import XCTest
@testable import TajikDictionary

final class CurriculumStreamingSelectionTests: XCTestCase {
    private typealias Row = DictionaryRepository.CurriculumMeta
    private typealias Selector = DictionaryRepository.CurriculumStreamSelector

    // Frozen original array-based selection; independent of the new row visitor.
    private func oldSelect(_ ordered: [Row], excluded: Set<Int64>, offset: Int,
                           limit: Int, preferCloze: Bool) -> [Row] {
        guard limit > 0 else { return [] }
        let unexcluded = ordered.filter { !excluded.contains($0.id) }
        guard offset > 0 else { return Array(unexcluded.prefix(limit)) }
        func rotate(_ rows: [Row]) -> [Row] {
            rows.filter { $0.learnRank > offset } + rows.filter { $0.learnRank <= offset }
        }
        if preferCloze {
            return Array((rotate(unexcluded.filter(\.hasCloze)) +
                          rotate(unexcluded.filter { !$0.hasCloze })).prefix(limit))
        }
        return Array(rotate(unexcluded).prefix(limit))
    }

    func testDeterministicStreamingSelectionMatchesFrozenOldArrayOrder() {
        var seed: UInt32 = 87431
        func next(_ n: Int) -> Int {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            return Int(seed % UInt32(n))
        }
        for _ in 0..<3000 {
            var rows: [Row] = (0..<next(120)).map { _ in
                Row(id: Int64(next(60) + 1), learnRank: next(52) - 2, hasCloze: next(3) == 0)
            }
            switch next(3) {
            case 0:
                rows.sort { $0.learnRank < $1.learnRank }
            case 1:
                rows.sort { a, b in
                    if a.hasCloze != b.hasCloze { return a.hasCloze && !b.hasCloze }
                    return a.learnRank < b.learnRank
                }
            default: break
            }
            let excluded = Set((1...60).filter { _ in next(4) == 0 }.map { Int64($0) })
            let offsets = [Int.min, -1, 0, 1, 25, 49, Int.max, next(55)]
            let limits = [-1, 0, 1, 3, 10, 50, 200, Int.max]
            let offset = offsets[next(offsets.count)]
            let limit = limits[next(limits.count)]
            for preferCloze in [false, true] {
                var selected = Selector(excludingIDs: excluded, offset: offset,
                                        limit: limit, preferCloze: preferCloze)
                for row in rows { selected.consume(row) }
                XCTAssertEqual(selected.selected(), oldSelect(rows, excluded: excluded,
                    offset: offset, limit: limit, preferCloze: preferCloze))
            }
        }
    }

    func testVisitRowsPreservesBindingOrderAndLateStepFailure() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var handle: OpaquePointer?
        let openResult = sqlite3_open(url.path, &handle)
        guard openResult == SQLITE_OK, let handle else {
            XCTFail("Could not create test database")
            return
        }
        XCTAssertEqual(sqlite3_close(handle), SQLITE_OK)
        let db = try SQLiteDatabase(path: url.path)
        var observed: [Int64] = []
        try db.visitRows("SELECT ? UNION ALL SELECT 2", bindings: [.int64(7)]) {
            observed.append($0.int64(0))
        }
        XCTAssertEqual(observed, [7, 2])
        XCTAssertEqual(try db.query("SELECT ? UNION ALL SELECT 2", bindings: [.int64(7)]) {
            $0.int64(0)
        }, observed)

        observed.removeAll()
        XCTAssertThrowsError(try db.visitRows("SELECT 1 UNION ALL SELECT abs(-9223372036854775808)") {
            observed.append($0.int64(0))
        }) { error in
            guard let sqliteError = error as? SQLiteError, case .stepFailed = sqliteError else {
                XCTFail("Expected step failure")
                return
            }
        }
        XCTAssertEqual(observed, [1])
        // Failed statement was finalized; the same read-only connection still works.
        XCTAssertEqual(try db.query("SELECT 9") { $0.int64(0) }, [9])
    }
}
