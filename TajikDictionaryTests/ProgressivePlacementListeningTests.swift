import Foundation
import XCTest
@testable import TajikDictionary

final class ProgressivePlacementListeningTests: XCTestCase {
    private typealias Stepper = DiagnosticPlacementEngine.AdaptiveStepper
    private enum FixtureError: Error { case expectedListening }
    private enum EvidenceKind: CaseIterable, Equatable { case exact, missing, wrongAudio, wrongBank }

    private func textResponse(_ item: DiagnosticItemKind, grammar: Bool?) -> DiagnosticRecordedResponse {
        guard let grammar else { return .init(itemId: item.id) }
        switch item {
        case .dualCloze(let value):
            return .init(itemId: item.id, blankInputs: value.blanks.map {
                $0.role == "grammar" && grammar ? ($0.accepted.first ?? "") : "not-a-valid-placement-answer"
            })
        case .morphology(let value):
            return .init(itemId: item.id, singleInput: grammar ? (value.accepted.first ?? "") : "not-a-valid-placement-answer")
        case .vocabProbe:
            return .init(itemId: item.id, singleInput: "not-a-valid-placement-answer")
        case .listening:
            return .init(itemId: item.id)
        }
    }

    private func reachListening(_ payload: DiagnosticPayload, anchor: DiagnosticAnchor,
                                grammar: Bool? = nil, version: Int? = 4) throws -> Stepper {
        let stepper = Stepper(payload: payload, mode: .full, anchor: anchor, routingVersion: version)
        let count = version == 3 || version == 4 ? 22 : 20
        for _ in 0..<count {
            let item = try XCTUnwrap(stepper.nextItem())
            if case .listening = item { XCTFail("Listening before text sections finish") }
            stepper.submitResponse(item: item, response: textResponse(item, grammar: grammar))
        }
        XCTAssertEqual(stepper.recordedResponses().count, count)
        return stepper
    }

    private func audio(_ stepper: Stepper) throws -> DiagnosticListeningItem {
        guard case .listening(let item)? = stepper.nextItem() else { throw FixtureError.expectedListening }
        return item
    }

    private func answer(_ stepper: Stepper, payload: DiagnosticPayload, item: DiagnosticListeningItem,
                        input: String, evidence: EvidenceKind = .exact) {
        var response = DiagnosticRecordedResponse(itemId: item.id, singleInput: input)
        switch evidence {
        case .exact:
            response.listeningEvidence = .completed(payload: payload, item: item)
        case .missing:
            break
        case .wrongAudio, .wrongBank:
            response.listeningEvidence = .init(
                version: DiagnosticListeningEvidence.currentVersion,
                payloadFingerprint: evidence == .wrongBank ? "retired-bank" : payload.fingerprint,
                itemID: item.id,
                audioFile: evidence == .wrongAudio ? "retired-audio" : item.audioFile
            )
        }
        stepper.submitResponse(item: .listening(item), response: response)
    }

    func testInitialBandFollowsActualGrammarTrajectoryNotVocabularyOrStaticB1() throws {
        let p = try DiagnosticLoader.loadBundled()
        let beginner = try reachListening(p, anchor: .starter)
        let advanced = try reachListening(p, anchor: .advanced)
        let mastered = try reachListening(p, anchor: .advanced, grammar: true)
        let struggling = try reachListening(p, anchor: .advanced, grammar: false)
        XCTAssertEqual(try audio(beginner).level, "A1")
        XCTAssertEqual(try audio(advanced).level, "B2")
        XCTAssertEqual(try audio(mastered).level, "C2")
        XCTAssertEqual(try audio(struggling).level, "A1")
        let blank = DiagnosticPlacementEngine.evaluate(payload: p, mode: .full,
            responses: advanced.recordedResponses(), skipListening: false)
        XCTAssertEqual(blank.grammar.answered, 0)
        XCTAssertEqual(blank.listening.answered, 0)
    }

    func testTwoExactSameDirectionAnswersMoveOneBandWithoutRepeatingAudio() throws {
        let p = try DiagnosticLoader.loadBundled()
        let stepper = try reachListening(p, anchor: .advanced)
        var ids = Set<String>()
        for (index, expectedBand) in ["B2", "B2", "C1", "C1", "B2", "B2"].enumerated() {
            let item = try audio(stepper)
            XCTAssertEqual(item.level, expectedBand)
            XCTAssertTrue(ids.insert(item.id).inserted)
            let accepted = try XCTUnwrap(item.accepted.first)
            let input = index == 2 || index == 3 ? "not-a-valid-listening-answer" : accepted
            answer(stepper, payload: p, item: item, input: input)
            let restored = try XCTUnwrap(Stepper(payload: p, draft: stepper.draft))
            XCTAssertEqual(restored.recordedResponses(), stepper.recordedResponses())
            XCTAssertEqual(restored.nextItem()?.id, stepper.nextItem()?.id)
        }
        XCTAssertEqual(ids.count, 6)
        XCTAssertTrue(stepper.canFinish(skipListening: false))
        XCTAssertEqual(stepper.recordedResponses().count, 28)
        let result = DiagnosticPlacementEngine.evaluate(payload: p, mode: .full,
            responses: stepper.recordedResponses(), skipListening: false)
        XCTAssertEqual(result.listening.answered, 6)
        XCTAssertEqual(result.listening.correct, 4)
        XCTAssertFalse(result.hasUnverifiedListeningEvidence)
        XCTAssertEqual(result.grammar.answered, 0)
        XCTAssertEqual(result.vocabulary.answered, 0)
    }

    func testBlankOrWrongPlaybackClearsStreakWithoutChangingBand() throws {
        let p = try DiagnosticLoader.loadBundled()
        for missing in EvidenceKind.allCases {
            let stepper = try reachListening(p, anchor: .advanced)
            let first = try audio(stepper)
            answer(stepper, payload: p, item: first, input: try XCTUnwrap(first.accepted.first))
            let second = try audio(stepper)
            // Exact receipt + blank is not evidence either. Other cases
            // deliberately carry the correct text but no qualifying receipt.
            let accepted = try XCTUnwrap(second.accepted.first)
            let invalidText = missing == .exact ? "" : accepted
            answer(stepper, payload: p, item: second, input: invalidText, evidence: missing)
            let third = try audio(stepper)
            XCTAssertEqual(third.level, "B2")
            answer(stepper, payload: p, item: third, input: try XCTUnwrap(third.accepted.first))
            XCTAssertEqual(try audio(stepper).level, "B2", "No confirmed two-answer streak")
            let observed = DiagnosticPlacementEngine.evaluate(payload: p, mode: .full,
                responses: stepper.recordedResponses(), skipListening: false)
            XCTAssertEqual(observed.listening.answered, 2)
            XCTAssertEqual(observed.listening.correct, 2)
            XCTAssertEqual(observed.hasUnverifiedListeningEvidence, missing != .exact)
        }
    }

    func testSparseCeilingFallbackIsUniqueAndAvailableForSixOffers() throws {
        let p = try DiagnosticLoader.loadBundled()
        let stepper = try reachListening(p, anchor: .advanced, grammar: true)
        var ids = Set<String>()
        var bands: [String] = []
        for _ in 0..<6 {
            let item = try audio(stepper)
            XCTAssertTrue(ids.insert(item.id).inserted)
            bands.append(item.level)
            answer(stepper, payload: p, item: item, input: try XCTUnwrap(item.accepted.first))
        }
        XCTAssertEqual(bands, ["C2", "C2", "C2", "C2", "C1", "C1"])
        XCTAssertEqual(ids.count, 6)
        XCTAssertTrue(stepper.canFinish(skipListening: false))
    }

    func testLegacyV1V2V3PersistedAudioSequenceRemainsFixedAndReplayable() throws {
        let p = try DiagnosticLoader.loadBundled()
        for version in [nil, 1, 2, 3] as [Int?] {
            let stepper = try reachListening(p, anchor: .advanced, version: version)
            for _ in 0..<2 {
                let item = try audio(stepper)
                XCTAssertEqual(item.level, "B1")
                answer(stepper, payload: p, item: item, input: try XCTUnwrap(item.accepted.first))
            }
            let stored = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(stepper.draft))
            let replay = try XCTUnwrap(Stepper(payload: p, draft: stored))
            XCTAssertEqual(replay.draft.routingVersion, version)
            XCTAssertEqual(replay.recordedResponses(), stepper.recordedResponses())
            XCTAssertEqual(try audio(replay).level, "B1")
            XCTAssertEqual(replay.nextItem()?.id, stepper.nextItem()?.id)
        }
    }

    func testFullV4ContinuesExactQuickV3PrefixAndSkipsOnlyAtAudioBoundary() throws {
        let p = try DiagnosticLoader.loadBundled()
        let quick = Stepper(payload: p, mode: .quick, anchor: .advanced, routingVersion: 3)
        while let item = quick.nextItem() {
            quick.submitResponse(item: item, response: textResponse(item, grammar: nil))
        }
        let prefix = quick.recordedResponses()
        let report = DiagnosticPlacementEngine.evaluate(payload: p, mode: .quick,
            responses: prefix, skipListening: false)
        let full = try XCTUnwrap(quick.continuation(matching: report))
        XCTAssertEqual(full.draft.routingVersion, 4)
        XCTAssertEqual(full.draft.quickPrefixCount, 9)
        XCTAssertEqual(full.recordedResponses(), prefix)
        full.skipListening()
        XCTAssertFalse(full.canFinish(skipListening: true))
        for _ in 9..<22 {
            let item = try XCTUnwrap(full.nextItem())
            full.submitResponse(item: item, response: textResponse(item, grammar: nil))
        }
        XCTAssertEqual(Array(full.recordedResponses().prefix(9)), prefix)
        XCTAssertEqual(Set(full.recordedResponses().map(\.itemId)).count, 22)
        XCTAssertEqual(try audio(full).level, "B2")
        full.skipListening()
        XCTAssertTrue(full.canFinish(skipListening: true))
        let result = DiagnosticPlacementEngine.evaluate(payload: p, mode: .full,
            responses: full.recordedResponses(), skipListening: true)
        XCTAssertTrue(result.listeningSkipped)
        XCTAssertEqual(result.listening.answered, 0)
        var invalidQuick = quick.draft
        invalidQuick.routingVersion = 4
        XCTAssertFalse(DiagnosticPlacementInputBudget.admits(invalidQuick))
        XCTAssertNil(Stepper(payload: p, draft: invalidQuick))
    }

    func testChangedPriorPlaybackProofCannotReplayIncompatibleV4Order() throws {
        let p = try DiagnosticLoader.loadBundled()
        let stepper = try reachListening(p, anchor: .advanced)
        for _ in 0..<3 {
            let item = try audio(stepper)
            answer(stepper, payload: p, item: item, input: try XCTUnwrap(item.accepted.first))
        }
        var tampered = stepper.draft
        tampered.responses[22].listeningEvidence = nil
        // Original 3rd audio was C1 only because both B2 answers qualified.
        XCTAssertNil(Stepper(payload: p, draft: tampered))
        XCTAssertFalse(Stepper.permitsFreshStart(replacing: tampered, payload: p))
        XCTAssertNotNil(Stepper(payload: p, draft: stepper.draft))
        XCTAssertTrue(Stepper.permitsFreshStart(replacing: stepper.draft, payload: p))
    }

    func testFreshStartCannotOverwriteUnreplayableSameSizedDraft() throws {
        let p = try DiagnosticLoader.loadBundled()
        XCTAssertTrue(Stepper.permitsFreshStart(replacing: nil, payload: p))
        XCTAssertFalse(Stepper.permitsFreshStart(replacing: nil, payload: nil))
        for version in [nil, 1, 2, 3, 4] as [Int?] {
            let s = Stepper(payload: p, mode: .full, anchor: .advanced, routingVersion: version)
            let first = try XCTUnwrap(s.nextItem())
            s.submitResponse(item: first, response: .init(itemId: first.id))
            let valid = s.draft
            XCTAssertTrue(Stepper.permitsFreshStart(replacing: valid, payload: p))
            XCTAssertFalse(Stepper.permitsFreshStart(replacing: valid, payload: nil))
            var wrongItem = valid
            wrongItem.responses[0] = .init(itemId: "unrecognized-item")
            XCTAssertTrue(DiagnosticPlacementInputBudget.admits(wrongItem))
            XCTAssertFalse(Stepper.permitsFreshStart(replacing: wrongItem, payload: p))
            // The admission checks are read-only. The invalid response and
            // original draft remain intact for later exact recovery.
            XCTAssertEqual(wrongItem.responses[0].itemId, "unrecognized-item")
            XCTAssertEqual(valid.responses, s.recordedResponses())
        }
        let wrongBank = PracticeDraft(fingerprint: "retired-bank", mode: .full,
            responses: [], anchor: .advanced, routingVersion: 4)
        XCTAssertTrue(DiagnosticPlacementInputBudget.admits(wrongBank))
        XCTAssertFalse(Stepper.permitsFreshStart(replacing: wrongBank, payload: p))
        var unknown = PracticeDraft(fingerprint: p.fingerprint, mode: .full,
            responses: [], anchor: .advanced, routingVersion: 4)
        unknown.routingVersion = 99
        XCTAssertFalse(Stepper.permitsFreshStart(replacing: unknown, payload: p))
    }
}
