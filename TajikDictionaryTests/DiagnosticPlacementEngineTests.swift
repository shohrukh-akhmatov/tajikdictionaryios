import XCTest
@testable import TajikDictionary

final class DiagnosticPlacementEngineTests: XCTestCase {
    private func loadPayload() throws -> DiagnosticPayload {
        try DiagnosticLoader.loadBundled()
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
    func testSelfAnchorSelectsNearestFirstProbeForQuickAndFullWithoutEvidence() throws {
        let payload = try loadPayload()
        for mode in [DiagnosticMode.quick, .full] {
            for anchor in DiagnosticAnchor.allCases {
                let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: mode, anchor: anchor)
                let first = try XCTUnwrap(stepper.nextItem())
                let available = payload.dualClozeItems.map(DiagnosticItemKind.dualCloze)
                XCTAssertEqual(abs(first.band - anchor.startBand),
                    available.map { abs($0.band - anchor.startBand) }.min())
                XCTAssertTrue(stepper.recordedResponses().isEmpty)
                stepper.submitResponse(item: first, response: .init(itemId: first.id))
                let saved = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(stepper.draft))
                XCTAssertEqual(saved.anchor, anchor)
                let resumed = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: saved))
                XCTAssertEqual(resumed.nextItem()?.id, stepper.nextItem()?.id)
            }
        }
    }

    func testLegacyDraftWithoutAnchorRetainsOriginalProbeOrdering() throws {
        let payload = try loadPayload()
        let legacy = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .quick, anchor: nil)
        let first = try XCTUnwrap(legacy.nextItem())
        legacy.submitResponse(item: first, response: .init(itemId: first.id))
        let saved = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(legacy.draft))
        XCTAssertNil(saved.anchor)
        let resumed = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: saved))
        XCTAssertEqual(resumed.nextItem()?.id, legacy.nextItem()?.id)
    }

}
