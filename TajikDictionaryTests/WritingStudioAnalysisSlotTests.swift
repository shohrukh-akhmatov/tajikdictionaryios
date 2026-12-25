import XCTest
@testable import TajikDictionary

final class WritingStudioAnalysisSlotTests: XCTestCase {
    func testLogicalCancellationCannotFreePhysicalSlot() throws {
        var slot = WritingStudioAnalysisSlot()
        let first = try XCTUnwrap(slot.begin())
        XCTAssertTrue(slot.isBusy)
        // Editing/cancelling the logical check does not call finish.
        for _ in 0..<10 {
            XCTAssertNil(slot.begin())
            XCTAssertEqual(slot.ticket, first)
        }
        XCTAssertTrue(slot.finish(first))
        XCTAssertFalse(slot.isBusy)
        let second = try XCTUnwrap(slot.begin())
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(slot.isBusy)
        XCTAssertFalse(slot.finish(first))
        XCTAssertEqual(slot.ticket, second)
        XCTAssertTrue(slot.finish(second))
        XCTAssertFalse(slot.isBusy)
    }

    func testUnrelatedCompletionNeverReleasesPermit() throws {
        var slot = WritingStudioAnalysisSlot()
        XCTAssertFalse(slot.finish(UUID()))
        let current = try XCTUnwrap(slot.begin())
        XCTAssertFalse(slot.finish(UUID()))
        XCTAssertNil(slot.begin())
        XCTAssertTrue(slot.finish(current))
        XCTAssertFalse(slot.finish(current))
        XCTAssertFalse(slot.isBusy)
    }
}
