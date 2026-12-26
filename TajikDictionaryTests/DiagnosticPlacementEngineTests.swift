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
                let available = payload.dualClozeItems.map(DiagnosticItemKind.dualCloze) +
                    payload.morphologyItems.map(DiagnosticItemKind.morphology)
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
        let legacy = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .quick, anchor: nil, routingVersion: nil)
        let first = try XCTUnwrap(legacy.nextItem())
        legacy.submitResponse(item: first, response: .init(itemId: first.id))
        let saved = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(legacy.draft))
        XCTAssertNil(saved.anchor)
        let resumed = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: saved))
        XCTAssertEqual(resumed.nextItem()?.id, legacy.nextItem()?.id)
    }

    private func response(_ item: DiagnosticItemKind, correct: Bool) -> DiagnosticRecordedResponse {
        switch item {
        case .dualCloze(let x):
            return .init(itemId: x.id, blankInputs: x.blanks.map { blank in
                blank.role == "grammar" && !correct ? "definitely-wrong-grammar" : (blank.accepted.first ?? "")
            })
        case .morphology(let x):
            return .init(itemId: x.id, singleInput: correct ? (x.accepted.first ?? "") : "definitely-wrong-grammar")
        case .vocabProbe(let x):
            return .init(itemId: x.id, singleInput: correct ? (x.accepted.first ?? "") : "definitely-wrong-vocabulary")
        case .listening: return .init(itemId: item.id)
        }
    }

    func testAdvancedDirectionalGrammarConfirmsOneSlipAndMovesOnlyAfterTwo() throws {
        let p = try loadPayload()
        for mode in [DiagnosticMode.quick, .full] {
            for passes in [false, true] {
                let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: mode, anchor: .advanced)
                let first = try XCTUnwrap(stepper.nextItem())
                XCTAssertEqual(first.band, 4)
                stepper.submitResponse(item: first, response: response(first, correct: passes))
                let second = try XCTUnwrap(stepper.nextItem())
                XCTAssertEqual(second.band, 4, "One real result must confirm at B2")
                stepper.submitResponse(item: second, response: response(second, correct: passes))
                let third = try XCTUnwrap(stepper.nextItem())
                XCTAssertEqual(third.band, passes ? 5 : 3)
                let draft = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(stepper.draft))
                XCTAssertEqual(draft.routingVersion, 2)
                XCTAssertEqual(DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: draft)?.nextItem()?.id, third.id)
            }
        }
    }

    func testDedicatedVocabularyStartsAtOwnAnchorAndBlankHoldsBand() throws {
        let p = try loadPayload()
        let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: .quick, anchor: .advanced)
        for _ in 0..<4 {
            let item = try XCTUnwrap(stepper.nextItem())
            let answer: DiagnosticRecordedResponse
            if case .dualCloze(let x) = item {
                answer = .init(itemId: x.id, blankInputs: x.blanks.map { $0.role == "grammar" ? "definitely-wrong-grammar" : "" })
            } else {
                answer = response(item, correct: false)
            }
            stepper.submitResponse(item: item, response: answer)
        }
        let firstVocab = try XCTUnwrap(stepper.nextItem())
        guard case .vocabProbe = firstVocab else { return XCTFail("Vocabulary section not reached") }
        XCTAssertEqual(firstVocab.band, 4)
        stepper.submitResponse(item: firstVocab, response: .init(itemId: firstVocab.id))
        XCTAssertEqual(stepper.nextItem()?.band, 4)
        var unknown = stepper.draft
        unknown.routingVersion = 99
        XCTAssertNil(DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: unknown))
    }

    func testDualVocabularyRoutesIndependentlyFromWrongGrammar() throws {
        let p = try loadPayload()
        let stepper = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: .quick, anchor: .advanced)
        for index in 0..<4 {
            let item = try XCTUnwrap(stepper.nextItem())
            if index < 2 {
                XCTAssertEqual(item.band, 4)
                guard case .dualCloze = item else { return XCTFail("Expected initial dual cloze") }
                stepper.submitResponse(item: item, response: response(item, correct: false))
            } else if case .dualCloze(let x) = item {
                // Real off-target vocabulary evidence must not rebase the
                // independent C1 vocabulary route to grammar's lower target.
                XCTAssertLessThan(item.band, 5)
                stepper.submitResponse(item: item, response: .init(itemId: x.id, blankInputs: x.blanks.map {
                    $0.role == "grammar" ? "definitely-wrong-grammar" : ($0.accepted.first ?? "")
                }))
            } else {
                if index == 2 { XCTAssertEqual(item.band, 3, "Vocab must not raise grammar") }
                stepper.submitResponse(item: item, response: response(item, correct: false))
            }
        }
        let firstVocab = try XCTUnwrap(stepper.nextItem())
        guard case .vocabProbe = firstVocab else { return XCTFail("Vocabulary section not reached") }
        XCTAssertEqual(firstVocab.band, 5, "Two correct B2 vocab answers independently raise target")
        let resumed = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: stepper.draft))
        XCTAssertEqual(resumed.nextItem()?.id, firstVocab.id)
    }

    func testPreviousFirstProbeAnchorDraftKeepsHistoricalSequence() throws {
        let p = try loadPayload()
        let legacy = DiagnosticPlacementEngine.AdaptiveStepper(payload: p, mode: .quick, anchor: .advanced, routingVersion: nil)
        let first = try XCTUnwrap(legacy.nextItem())
        legacy.submitResponse(item: first, response: response(first, correct: false))
        let saved = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(legacy.draft))
        XCTAssertNil(saved.routingVersion)
        XCTAssertEqual(DiagnosticPlacementEngine.AdaptiveStepper(payload: p, draft: saved)?.nextItem()?.id,
                       legacy.nextItem()?.id)
    }

}
