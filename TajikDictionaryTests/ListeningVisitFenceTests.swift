import Foundation
import XCTest
@testable import TajikDictionary

final class ListeningVisitFenceTests: XCTestCase {
    @MainActor
    private func identity(_ id: String = "A", activation: UUID = UUID(),
                          session: UUID = UUID(), role: ProfileKind = .adult,
                          mode: DictionaryMode = .tjEn,
                          objects: [NSObject]) -> ListeningVisitIdentity {
        let owner = WordGameMountedOwner(
            settingsID: ObjectIdentifier(objects[0]), profileID: id, createdAtMs: 42,
            kind: role, activation: activation, contextID: ObjectIdentifier(objects[1]),
            containerID: ObjectIdentifier(objects[2])
        )
        return .init(origin: .init(owner: owner, practiceSessionID: session, mode: mode),
                     repositoryID: ObjectIdentifier(objects[3]))
    }

    @MainActor
    func testAcceptsOnlyCurrentMountedOwnerAndStep() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID()
        let owner = identity(activation: activation, session: session, objects: objects)
        let fence = ListeningVisitFence()
        XCTAssertNil(fence.begin(observed: nil, foreground: true))
        XCTAssertNil(fence.begin(observed: owner, foreground: false))
        let first = try XCTUnwrap(fence.begin(observed: owner, foreground: true))
        XCTAssertTrue(fence.allows(first, observed: owner, foreground: true))
        XCTAssertFalse(fence.allows(first, observed: owner, foreground: false))
        XCTAssertFalse(fence.allows(first, observed: nil, foreground: true))

        fence.advance()
        let next = try XCTUnwrap(fence.step)
        XCTAssertEqual(next.visitID, first.visitID)
        XCTAssertNotEqual(next.generation, first.generation)
        XCTAssertFalse(fence.allows(first, observed: owner, foreground: true))
        XCTAssertTrue(fence.allows(next, observed: owner, foreground: true))
    }

    @MainActor
    func testOwnerModeRoleAndRepositoryChangesDenyEvenSameIDABA() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID()
        let owner = identity(activation: activation, session: session, objects: objects)
        let fence = ListeningVisitFence()
        let first = try XCTUnwrap(fence.begin(observed: owner, foreground: true))
        XCTAssertFalse(fence.allows(first, observed: identity("B", activation: activation, session: session, objects: objects), foreground: true))
        XCTAssertFalse(fence.allows(first, observed: identity(activation: UUID(), session: session, objects: objects), foreground: true))
        XCTAssertFalse(fence.allows(first, observed: identity(activation: activation, session: UUID(), objects: objects), foreground: true))
        XCTAssertFalse(fence.allows(first, observed: identity(activation: activation, session: session, role: .child, objects: objects), foreground: true))
        XCTAssertFalse(fence.allows(first, observed: identity(activation: activation, session: session, mode: .tjRu, objects: objects), foreground: true))
        var other = objects
        other[3] = NSObject()
        XCTAssertFalse(fence.allows(first, observed: identity(activation: activation, session: session, objects: other), foreground: true))
        XCTAssertTrue(fence.retire())
        XCTAssertFalse(fence.allows(first, observed: owner, foreground: true))
        XCTAssertNil(fence.begin(observed: owner, foreground: true))
        XCTAssertFalse(fence.retire())
    }

    @MainActor
    func testByteDistinctProfileIDsDoNotMatch() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let activation = UUID(), session = UUID()
        let a = identity("\u{00E9}", activation: activation, session: session, objects: objects)
        let b = identity("e\u{0301}", activation: activation, session: session, objects: objects)
        XCTAssertEqual(a.origin.owner.profileID, b.origin.owner.profileID)
        XCTAssertNotEqual(a, b)
        let fence = ListeningVisitFence()
        let admitted = try XCTUnwrap(fence.begin(observed: a, foreground: true))
        XCTAssertFalse(fence.allows(admitted, observed: b, foreground: true))
    }

    func testListeningModesExcludeHandsFreeAndPreserveManualAndDictation() {
        XCTAssertEqual(ListeningModeTab.allCases, [.manual, .fillInBlank])
        XCTAssertEqual(ListeningModeTab.manual.rawValue, 0)
        XCTAssertEqual(ListeningModeTab.fillInBlank.rawValue, 1)
    }

    func testClipCompletionRequiresActualStartAndExactLiveOperation() throws {
        var fence = ListeningClipFence()
        let a = fence.begin()
        let sourceA = try XCTUnwrap(fence.bindSource(a))
        XCTAssertTrue(fence.acceptsSource(a, source: sourceA))
        XCTAssertEqual(fence.finished(a, successfully: true), .unavailable)
        XCTAssertNil(fence.finished(a, successfully: true))
        let b = fence.begin()
        XCTAssertFalse(fence.acceptsSource(a, source: sourceA))
        XCTAssertFalse(fence.started(a))
        XCTAssertNil(fence.finished(a, successfully: true))
        let first = try XCTUnwrap(fence.bindSource(b))
        let second = try XCTUnwrap(fence.bindSource(b))
        XCTAssertFalse(fence.acceptsSource(b, source: first))
        XCTAssertTrue(fence.acceptsSource(b, source: second))
        XCTAssertTrue(fence.started(b))
        XCTAssertFalse(fence.started(b))
        XCTAssertEqual(fence.finished(b, successfully: true), .completed)
        XCTAssertFalse(fence.acceptsSource(b, source: second))
        XCTAssertNil(fence.finished(b, successfully: false))
    }

    func testUnavailableAndRetiredClipCannotBecomeCompleted() throws {
        var fence = ListeningClipFence()
        let missing = fence.begin()
        XCTAssertEqual(fence.finished(missing, successfully: false), .unavailable)
        let old = fence.begin()
        let source = try XCTUnwrap(fence.bindSource(old))
        XCTAssertTrue(fence.started(old))
        fence.invalidate()
        XCTAssertFalse(fence.acceptsSource(old, source: source))
        XCTAssertNil(fence.finished(old, successfully: true))
        let next = fence.begin()
        XCTAssertTrue(fence.started(next))
        XCTAssertEqual(fence.finished(next, successfully: false), .unavailable)
    }

    @MainActor
    func testPromptEvidenceRequiresExactBytesAnswerSetAndRenderedGeneration() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(objects: objects), fence = ListeningVisitFence()
        let step = try XCTUnwrap(fence.begin(observed: owner, foreground: true))
        func proof(_ step: ListeningVisitFence.Step, _ text: String, _ answers: [String]) -> ListeningPromptEvidence {
            .init(step: step, entryID: 7, language: .english, prompt: Array(text.utf8),
                  target: Array("word".utf8), answers: answers.map { Array($0.utf8) })
        }
        let original = proof(step, "sound", ["word"])
        XCTAssertEqual(original, proof(step, "sound", ["word"]))
        XCTAssertNotEqual(original, proof(step, "different", ["word"]))
        XCTAssertNotEqual(original, proof(step, "sound", ["other"]))
        XCTAssertNotEqual(proof(step, "\u{00e9}", ["word"]), proof(step, "e\u{0301}", ["word"]))
        fence.advance()
        let successor = try XCTUnwrap(fence.step)
        XCTAssertNotEqual(original, proof(successor, "sound", ["word"]))
    }

    @MainActor
    func testOldInputModeAndDraftCannotBeAppliedAfterSwitchOrABAReturn() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(objects: objects), visit = ListeningVisitFence()
        let step = try XCTUnwrap(visit.begin(observed: owner, foreground: true))
        let prompt = ListeningPromptEvidence(step: step, entryID: 7, language: .english,
            prompt: Array("the word".utf8), target: Array("word".utf8), answers: [Array("word".utf8)])
        let first = ListeningInputStamp(generation: UUID(), usesTiles: true, prompt: prompt)
        let switched = ListeningInputStamp(generation: UUID(), usesTiles: false, prompt: prompt)
        XCTAssertTrue(first.matches(generation: first.generation, usesTiles: true, prompt: prompt))
        XCTAssertFalse(first.matches(generation: switched.generation, usesTiles: false, prompt: prompt))
        XCTAssertFalse(first.matches(generation: switched.generation, usesTiles: true, prompt: prompt))
        XCTAssertFalse(switched.matches(generation: first.generation, usesTiles: false, prompt: prompt))
        let returned = ListeningInputStamp(generation: UUID(), usesTiles: true, prompt: prompt)
        XCTAssertFalse(first.matches(generation: returned.generation, usesTiles: true, prompt: prompt))
        XCTAssertTrue(returned.matches(generation: returned.generation, usesTiles: true, prompt: prompt))
        // The exact same audio prompt remains valid across a deliberate input-mode switch.
        XCTAssertEqual(first.prompt, switched.prompt)

        let oldDraft = ListeningQuizDraft(input: first, answer: Array("the word".utf8), tileIndices: [0, 1])
        XCTAssertTrue(oldDraft.matches(answer: "the word", tileIndices: [0, 1]))
        XCTAssertFalse(oldDraft.matches(answer: "word the", tileIndices: [0, 1]))
        XCTAssertFalse(oldDraft.matches(answer: "the word", tileIndices: [1, 0]))
        let textDraft = ListeningQuizDraft(input: switched, answer: Array("\u{00e9}".utf8), tileIndices: [])
        XCTAssertTrue(textDraft.matches(answer: "\u{00e9}", tileIndices: []))
        XCTAssertFalse(textDraft.matches(answer: "e\u{0301}", tileIndices: []))
        XCTAssertFalse(textDraft.matches(answer: "\u{00e9}", tileIndices: [0]))
    }

    @MainActor
    func testDictationDraftRejectsOversizedRawTextBeforeCopyingAndCanRecover() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let owner = identity(objects: objects), visit = ListeningVisitFence()
        let step = try XCTUnwrap(visit.begin(observed: owner, foreground: true))
        let prompt = ListeningPromptEvidence(step: step, entryID: 7, language: .english,
            prompt: Array("word".utf8), target: Array("word".utf8), answers: [])
        let input = ListeningInputStamp(generation: UUID(), usesTiles: false, prompt: prompt)
        let exactLimit = String(repeating: "é", count: 2_000)
        let oversized = exactLimit + "x"
        let bounded = try XCTUnwrap(ListeningQuizDraft.capture(input: input, answer: exactLimit, tileIndices: []))
        XCTAssertEqual(bounded.answer.count, 4_000)
        XCTAssertTrue(bounded.matches(answer: exactLimit, tileIndices: []))
        XCTAssertNil(ListeningQuizDraft.capture(input: input, answer: oversized, tileIndices: []))
        XCTAssertFalse(bounded.matches(answer: oversized, tileIndices: []))
        let invalidDraft = ListeningQuizDraft(input: input, answer: [UInt8](repeating: 32, count: 4_001), tileIndices: [])
        XCTAssertFalse(invalidDraft.matches(answer: String(repeating: " ", count: 4_001), tileIndices: []))
        XCTAssertNotNil(ListeningQuizDraft.capture(input: input, answer: "word", tileIndices: []))
    }

    func testWordOnlyDictationAlwaysUsesTextWithoutChangingSentencePreference() {
        XCTAssertFalse(ListeningQuizDraft.effectiveUsesTiles(preference: false, hasCloze: false))
        XCTAssertFalse(ListeningQuizDraft.effectiveUsesTiles(preference: true, hasCloze: false))
        XCTAssertFalse(ListeningQuizDraft.effectiveUsesTiles(preference: false, hasCloze: true))
        XCTAssertTrue(ListeningQuizDraft.effectiveUsesTiles(preference: true, hasCloze: true))
    }

}
