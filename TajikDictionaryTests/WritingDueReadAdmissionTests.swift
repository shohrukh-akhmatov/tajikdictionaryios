import SwiftData
import XCTest
@testable import TajikDictionary

final class WritingDueReadAdmissionTests: XCTestCase {
    func testFetchHasOneSentinelBeyondTheAdmittedRows() {
        XCTAssertEqual(WritingDueReadAdmission.descriptor().fetchLimit,
                       WritingDueReadAdmission.maximumRows + 1)
    }

    func testCompleteReadPreservesEveryRowInOrder() {
        let rows = Array(0..<WritingDueReadAdmission.maximumRows)
        let candidates = WritingDueReadAdmission.projectComplete(rows) { $0 * 2 }
        XCTAssertEqual(candidates, rows.map { $0 * 2 })
        XCTAssertEqual(WritingDueReadAdmission.projectComplete([Int]()) { $0 }, [])
    }

    func testOverflowRejectsBeforeAnyProjectionOrPartialSelection() {
        var projections = 0
        let rows = Array(0...WritingDueReadAdmission.maximumRows)
        let candidates = WritingDueReadAdmission.projectComplete(rows) {
            projections += 1
            return $0
        }
        XCTAssertNil(candidates)
        XCTAssertEqual(projections, 0)
    }
}
