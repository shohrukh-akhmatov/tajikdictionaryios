import Foundation
import XCTest
@testable import TajikDictionary

final class PlacementListeningEvidenceTests: XCTestCase {
    private let attempt = UUID()
    private let item = UUID()
    private let foregroundVisit = UUID()
    private let request = UUID()

    private func scope(owner: String = "exact-owner-incarnation", attempt: UUID? = nil,
                       item: UUID? = nil, visit: UUID? = nil,
                       itemID: String = "listening-1", audio: String = "audio/diagnostic.mp3")
        -> PlacementListeningScope<String> {
        .init(owner: owner, attempt: attempt ?? self.attempt, item: item ?? self.item,
              foregroundVisit: visit ?? foregroundVisit, itemID: Array(itemID.utf8), audioFile: Array(audio.utf8))
    }

    private func playback(scope: PlacementListeningScope<String>? = nil, id: UUID? = nil,
                          count: Int = 4) -> PlacementListeningPlayback<String> {
        .init(scope: scope ?? self.scope(), request: id ?? request, replayCountBeforeStart: count)
    }

    func testOnlySuccessfulFinishOfExactNewNativeStartQualifies() {
        let requested = playback()
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: requested,
            replayCount: 4, didFinishSuccessfully: false)) // no start
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: requested,
            replayCount: 4, didFinishSuccessfully: true)) // previous clip completed
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: requested,
            replayCount: 5, didFinishSuccessfully: false)) // started, paused, failed or still playing
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: requested,
            replayCount: 6, didFinishSuccessfully: true)) // different request completed
        XCTAssertTrue(requested.qualifies(current: scope(), currentPlayback: requested,
            replayCount: 5, didFinishSuccessfully: true))
        let overflow = playback(count: Int.max)
        XCTAssertFalse(overflow.qualifies(current: scope(), currentPlayback: overflow,
            replayCount: Int.max, didFinishSuccessfully: true))
    }

    func testRetiredOwnerForegroundItemAndAssetNeverReceiveListeningEvidence() {
        let requested = playback()
        let candidates: [PlacementListeningScope<String>?] = [
            nil, scope(owner: "replacement-owner-incarnation"), scope(attempt: UUID()),
            scope(item: UUID()), scope(visit: UUID()), scope(itemID: "other-item"),
            scope(audio: "audio/other.mp3"),
        ]
        for current in candidates {
            XCTAssertFalse(requested.qualifies(current: current, currentPlayback: requested,
                replayCount: 5, didFinishSuccessfully: true))
        }
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: nil,
            replayCount: 5, didFinishSuccessfully: true))
        XCTAssertFalse(requested.qualifies(current: scope(), currentPlayback: playback(id: UUID()),
            replayCount: 5, didFinishSuccessfully: true))
    }

    func testReplayHasIndependentReceiptAndCannotBorrowPreviousCompletion() {
        let first = playback()
        XCTAssertTrue(first.qualifies(current: scope(), currentPlayback: first,
            replayCount: 5, didFinishSuccessfully: true))
        let next = playback(id: UUID(), count: 5)
        XCTAssertFalse(next.qualifies(current: scope(), currentPlayback: next,
            replayCount: 5, didFinishSuccessfully: true))
        XCTAssertFalse(first.qualifies(current: scope(), currentPlayback: next,
            replayCount: 6, didFinishSuccessfully: true))
        XCTAssertTrue(next.qualifies(current: scope(), currentPlayback: next,
            replayCount: 6, didFinishSuccessfully: true))
    }

    func testLegacyAnswersRemainInDraftButDoNotBecomeListeningMeasurements() throws {
        let payload = try DiagnosticLoader.loadBundled()
        let items = Array(payload.listeningItems.prefix(3))
        XCTAssertEqual(items.count, 3)
        let legacy = items.map { DiagnosticRecordedResponse(itemId: $0.id, singleInput: $0.accepted.first ?? "") }
        let result = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: legacy, skipListening: false)
        XCTAssertEqual(result.listening.offered, 3)
        XCTAssertEqual(result.listening.answered, 0)
        XCTAssertEqual(result.listening.correct, 0)
        XCTAssertEqual(result.unverifiedListeningOffers, 3)
        XCTAssertFalse(result.listening.measured)
        XCTAssertTrue(result.hasUnverifiedListeningEvidence)
        XCTAssertEqual(result.listeningGuidance, "Not measured · previous audio evidence unavailable")
        XCTAssertTrue(legacy.allSatisfy { $0.listeningEvidence == nil })
        let encoded = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode([DiagnosticRecordedResponse].self, from: encoded)
        XCTAssertEqual(decoded, legacy)
    }

    func testMixedDraftResumeRetainsOnlyExactCompletedAudioEvidenceAndExistingAxes() throws {
        let payload = try DiagnosticLoader.loadBundled()
        let original = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .full, routingVersion: 2)
        var listening = 0
        while let item = original.nextItem() {
            var response = DiagnosticRecordedResponse(itemId: item.id)
            switch item {
            case .dualCloze(let data): response.blankInputs = data.blanks.map { $0.accepted.first ?? "" }
            case .morphology(let data): response.singleInput = data.accepted.first ?? ""
            case .vocabProbe(let data): response.singleInput = data.accepted.first ?? ""
            case .listening(let data):
                listening += 1
                response.singleInput = data.accepted.first ?? ""
                if listening > 1 { response.listeningEvidence = .completed(payload: payload, item: data) }
            }
            original.submitResponse(item: item, response: response)
        }
        XCTAssertEqual(listening, 3)
        let restoredDraft = try JSONDecoder().decode(PracticeDraft.self,
            from: JSONEncoder().encode(original.draft))
        let restored = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: restoredDraft))
        XCTAssertEqual(restored.recordedResponses(), original.recordedResponses())
        let mixed = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: restored.recordedResponses(), skipListening: false)
        XCTAssertEqual(mixed.listening.offered, 3)
        XCTAssertEqual(mixed.listening.answered, 2)
        XCTAssertEqual(mixed.listening.correct, 2)
        XCTAssertEqual(mixed.unverifiedListeningOffers, 1)
        XCTAssertFalse(mixed.listening.measured)
        XCTAssertTrue(mixed.hasUnverifiedListeningEvidence)
        var qualified = restored.recordedResponses()
        for index in qualified.indices {
            if let item = payload.listeningById[qualified[index].itemId] {
                qualified[index].listeningEvidence = .completed(payload: payload, item: item)
            }
        }
        let full = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: qualified, skipListening: false)
        XCTAssertEqual(full.grammar, mixed.grammar)
        XCTAssertEqual(full.vocabulary, mixed.vocabulary)
        XCTAssertEqual(full.listening.offered, 3)
        XCTAssertEqual(full.listening.answered, 3)
        XCTAssertEqual(full.listening.correct, 3)
        XCTAssertTrue(full.listening.measured)
        XCTAssertFalse(full.hasUnverifiedListeningEvidence)
        let skipped = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: qualified, skipListening: true)
        XCTAssertTrue(skipped.listeningGuidance.hasPrefix("Not measured · skipped"))
        // A deliberate "I don't know" after verified audio still records the
        // offered item with the established blank-answer scoring contract.
        let last = try XCTUnwrap(qualified.lastIndex(where: { payload.listeningById[$0.itemId] != nil }))
        qualified[last].singleInput = ""
        let unknown = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: qualified, skipListening: false)
        XCTAssertEqual(unknown.listening.offered, 3)
        XCTAssertEqual(unknown.listening.answered, 2)
        XCTAssertFalse(unknown.listening.measured)
        XCTAssertFalse(unknown.hasUnverifiedListeningEvidence)
    }

    func testMismatchedOrFutureAudioEvidenceDoesNotMeasure() throws {
        let payload = try DiagnosticLoader.loadBundled()
        let item = try XCTUnwrap(payload.listeningItems.first)
        let valid = DiagnosticListeningEvidence.completed(payload: payload, item: item)
        XCTAssertTrue(valid.matches(payload: payload, item: item))
        let invalid = [
            DiagnosticListeningEvidence(version: 2, payloadFingerprint: valid.payloadFingerprint, itemID: valid.itemID, audioFile: valid.audioFile),
            DiagnosticListeningEvidence(version: 1, payloadFingerprint: "different-bank", itemID: valid.itemID, audioFile: valid.audioFile),
            DiagnosticListeningEvidence(version: 1, payloadFingerprint: valid.payloadFingerprint, itemID: "different-item", audioFile: valid.audioFile),
            DiagnosticListeningEvidence(version: 1, payloadFingerprint: valid.payloadFingerprint, itemID: valid.itemID, audioFile: "other.mp3"),
        ]
        for evidence in invalid {
            XCTAssertFalse(evidence.matches(payload: payload, item: item))
            let report = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
                responses: [.init(itemId: item.id, singleInput: item.accepted.first ?? "", listeningEvidence: evidence)],
                skipListening: false)
            XCTAssertEqual(report.listening.offered, 1)
            XCTAssertEqual(report.listening.answered, 0)
            XCTAssertTrue(report.hasUnverifiedListeningEvidence)
        }
    }

    func testLegacyAggregateRoundtripPreservesCountsButLabelsAudioEvidenceUnavailable() throws {
        var legacy = DiagnosticReport()
        for _ in 0..<3 {
            legacy.listening.add("water", accepted: ["water"])
            legacy.grammar.add("answer", accepted: ["answer"])
        }
        let data = try JSONEncoder().encode(legacy)
        let restored = try JSONDecoder().decode(DiagnosticReport.self, from: data)
        XCTAssertEqual(restored, legacy)
        XCTAssertNil(restored.listeningEvidenceVersion)
        XCTAssertNil(restored.unverifiedListeningOffers)
        XCTAssertEqual(restored.listening.correct, 3)
        XCTAssertEqual(restored.listening.answered, 3)
        XCTAssertEqual(restored.grammar.correct, 3)
        XCTAssertTrue(restored.hasUnverifiedListeningEvidence)
        XCTAssertEqual(restored.listeningGuidance, "Not measured · previous audio evidence unavailable")
    }
    func testVersion3SixListeningOffersMeasureOnlyExactQualifiedAudio() throws {
        let payload = try DiagnosticLoader.loadBundled()
        let original = DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, mode: .full)
        var listening = 0
        while let item = original.nextItem() {
            var response = DiagnosticRecordedResponse(itemId: item.id)
            switch item {
            case .dualCloze(let data): response.blankInputs = data.blanks.map { $0.accepted.first ?? "" }
            case .morphology(let data): response.singleInput = data.accepted.first ?? ""
            case .vocabProbe(let data): response.singleInput = data.accepted.first ?? ""
            case .listening(let data):
                listening += 1
                response.singleInput = data.accepted.first ?? ""
                if listening == 1 || listening == 2 {
                    response.listeningEvidence = .completed(payload: payload, item: data)
                } else if listening == 3 {
                    // Wrong item receipt is not qualified even if answer text is correct.
                    let other = try XCTUnwrap(payload.listeningItems.first { $0.id != data.id })
                    response.listeningEvidence = .completed(payload: payload, item: other)
                } else if listening == 4 {
                    // Exact audio, but no typed answer, is not inferred evidence.
                    response.listeningEvidence = .completed(payload: payload, item: data)
                    response.singleInput = ""
                }
            }
            original.submitResponse(item: item, response: response)
        }
        XCTAssertEqual(listening, 6)
        XCTAssertEqual(original.recordedResponses().count, 28)
        XCTAssertTrue(original.canFinish(skipListening: false))
        let restoredDraft = try JSONDecoder().decode(PracticeDraft.self, from: JSONEncoder().encode(original.draft))
        let restored = try XCTUnwrap(DiagnosticPlacementEngine.AdaptiveStepper(payload: payload, draft: restoredDraft))
        XCTAssertEqual(restored.recordedResponses(), original.recordedResponses())
        let report = DiagnosticPlacementEngine.evaluate(payload: payload, mode: .full,
            responses: restored.recordedResponses(), skipListening: false)
        XCTAssertEqual(report.listening.offered, 6)
        XCTAssertEqual(report.listening.answered, 2)
        XCTAssertEqual(report.listening.correct, 2)
        XCTAssertEqual(report.unverifiedListeningOffers, 3)
        XCTAssertFalse(report.listening.measured)
        XCTAssertTrue(report.hasUnverifiedListeningEvidence)
        XCTAssertGreaterThan(report.grammar.answered, 0)
        XCTAssertGreaterThan(report.vocabulary.answered, 0)
    }

}
