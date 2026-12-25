import XCTest
@testable import TajikDictionary

final class AssessmentEditorMeasurementBudgetTests: XCTestCase {
    func testShortAndBoundaryTextRetainExistingMeasurement() {
        XCTAssertTrue(AssessmentEditorMeasurementBudget.permitsFullMeasurement(""))
        XCTAssertTrue(AssessmentEditorMeasurementBudget.permitsFullMeasurement("Edit this sentence."))
        XCTAssertTrue(AssessmentEditorMeasurementBudget.permitsFullMeasurement(String(repeating: "a", count: 4000)))
        XCTAssertTrue(AssessmentEditorMeasurementBudget.permitsFullMeasurement(String(repeating: "ӯ", count: 2000)))
        XCTAssertTrue(AssessmentEditorMeasurementBudget.permitsFullMeasurement(String(repeating: "🙂", count: 1000)))
    }

    func testOversizedMultilingualTextBypassesFullMeasurementWithoutMutation() {
        for raw in [
            String(repeating: "a", count: 4001),
            String(repeating: "ӯ", count: 2001),
            String(repeating: "🙂", count: 1001)
        ] {
            let originalBytes = Array(raw.utf8)
            XCTAssertFalse(AssessmentEditorMeasurementBudget.permitsFullMeasurement(raw))
            XCTAssertEqual(Array(raw.utf8), originalBytes)
        }
    }
}
