import XCTest
@testable import TajikDictionary

final class DiagnosticPlacementEngineTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadPayload() throws -> DiagnosticPayload {
        try DiagnosticLoader.load(from: Self.repoRootURL.appendingPathComponent("shared/dist/placement_diagnostic.json"))
    }

    func testOnlyEnglishTargetsSupportTheCheck() {
        XCTAssertEqual(Set(DictionaryMode.allCases.filter(\.supportsEnglishPractice)), [.tjEn, .uzEn, .ruEn])
    }

    func testSparseAndBlankResponsesAreNotMeasured() throws {
        let result = DiagnosticPlacementEngine.evaluate(
            payload: try loadPayload(), mode: .quick,
            responses: [.init(itemId: "VP-01", singleInput: "water"), .init(itemId: "VP-02")],
            skipListening: false
        )
        XCTAssertEqual(result.vocabulary.correct, 1)
        XCTAssertEqual(result.vocabulary.answered, 1)
        XCTAssertFalse(result.vocabulary.measured)
        XCTAssertEqual(result.listening.offered, 0)
    }

    func testFullCheckOffersThreeDistinctListeningItemsEvenWithBlankAnswers() throws {
        let payload = try loadPayload()
        let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .full)
        var listening = Set<String>()
        while let item = stepper.nextItem() {
            if case .listening = item { listening.insert(item.id) }
            stepper.submitResponse(item: item, response: .init(itemId: item.id))
        }
        XCTAssertEqual(listening.count, 3)
        let report = DiagnosticPlacementEngine.evaluate(
            payload: payload, mode: .full, responses: stepper.recordedResponses(), skipListening: false
        )
        XCTAssertEqual(report.listening.offered, 3)
        XCTAssertEqual(report.listening.answered, 0)
        XCTAssertFalse(report.listening.measured)
    }
}
