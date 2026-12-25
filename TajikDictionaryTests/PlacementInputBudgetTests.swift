import XCTest
@testable import TajikDictionary

final class PlacementInputBudgetTests: XCTestCase {
    func testUTF8BoundaryAndCombinedBlankSeparators() {
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "a", count: 4000)))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "a", count: 4001)))
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "ӯ", count: 2000)))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "ӯ", count: 2001)))
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "🙂", count: 1000)))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(singleInput: String(repeating: "🙂", count: 1001)))

        let first = String(repeating: "a", count: 1999)
        let second = String(repeating: "b", count: 2000)
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(blankInputs: [first, second]))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(blankInputs: [first, second + "b"]))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(singleInput: "x", blankInputs: [first, second]))
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(blankInputs: [String(repeating: "a", count: 3999), ""]))
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(blankInputs: [String(repeating: "a", count: 4000), ""]))
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits())
    }

    func testOversizedResponseNeverEntersAdaptiveStateOrResumesExistingDraft() throws {
        let payload = try DiagnosticLoader.loadBundled()
        let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .quick)
        let item = try XCTUnwrap(stepper.nextItem())
        let raw = String(repeating: "a", count: 4001)
        let oversized = DiagnosticRecordedResponse(itemId: item.id, singleInput: raw)
        stepper.submitResponse(item: item, response: oversized)
        XCTAssertTrue(stepper.recordedResponses().isEmpty)
        XCTAssertEqual(stepper.nextItem()?.id, item.id)

        let legacy = PracticeDraft(fingerprint: payload.fingerprint, mode: .quick, responses: [oversized])
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(legacy))
        XCTAssertNil(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: legacy))
        XCTAssertEqual(legacy.responses.first?.singleInput, raw) // Original legacy text untouched.

        let valid = DiagnosticRecordedResponse(itemId: item.id)
        stepper.submitResponse(item: item, response: valid)
        XCTAssertEqual(stepper.recordedResponses(), [valid])
        XCTAssertNotNil(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: stepper.draft))
    }

    func testOverflowDoesNotGradeOrPublishPartialEvidence() throws {
        let raw = String(repeating: "x", count: 4001)
        XCTAssertFalse(DiagnosticAnswerGrader.gradeBlank(raw, accepted: [raw], typoTolerance: false))
        let result = DiagnosticPlacementEngine.evaluate(
            payload: try DiagnosticLoader.loadBundled(), mode: .quick,
            responses: [.init(itemId: "VP-01", singleInput: "water"),
                        .init(itemId: "VP-02", singleInput: raw)],
            skipListening: false
        )
        XCTAssertEqual(result.vocabulary.answered, 0)
        XCTAssertEqual(result.vocabulary.correct, 0)
        XCTAssertEqual(result.vocabulary.offered, 0)
        XCTAssertFalse(result.vocabulary.measured)
        XCTAssertEqual(result.listening.offered, 0)
    }
}
