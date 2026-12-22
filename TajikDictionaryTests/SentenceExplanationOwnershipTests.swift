import Foundation
import XCTest
@testable import TajikDictionary

final class SentenceExplanationOwnershipTests: XCTestCase {
    func testExactParentReceiptDeniesOwnerStoreRoleModeSessionVisitAndRawTextChanges() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let otherContext = NSObject()
        let otherContainer = NSObject()
        let otherRepository = NSObject()
        let repository = NSObject()
        let activation = UUID()
        let session = UUID()
        let visit = UUID()
        func owner(kind: ProfileKind = .adult, profile: String = "learner",
                   created: Int64 = 1, contextID: ObjectIdentifier? = nil,
                   containerID: ObjectIdentifier? = nil, activationID: UUID? = nil,
                   sessionID: UUID? = nil, studyMode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
            .init(owner: .init(settingsID: ObjectIdentifier(settings), profileID: profile,
                createdAtMs: created, kind: kind, activation: activationID ?? activation,
                contextID: contextID ?? ObjectIdentifier(context),
                containerID: containerID ?? ObjectIdentifier(container)),
                practiceSessionID: sessionID ?? session, mode: studyMode)
        }
        let original = owner()
        let request = SentenceExplanationRequest(owner: original, readerVisit: visit,
            readerText: "café. Another sentence.", sentence: "café", mode: .tjRu,
            repositoryID: ObjectIdentifier(repository))
        func allows(_ current: WordGameLaunchOrigin?, visitID: UUID? = nil,
                    text: String = "café. Another sentence.", mode: DictionaryMode = .tjRu,
                    repositoryID: ObjectIdentifier? = nil) -> Bool {
            request.matches(owner: current, visit: visitID ?? visit, readerText: text, mode: mode,
                            repositoryID: repositoryID ?? ObjectIdentifier(repository))
        }
        // Reader direction is independent of the captured study direction.
        XCTAssertTrue(allows(original))
        XCTAssertFalse(allows(nil))
        XCTAssertFalse(allows(owner(kind: .child)))
        XCTAssertFalse(allows(owner(profile: "other")))
        XCTAssertFalse(allows(owner(created: 2)))
        XCTAssertFalse(allows(owner(contextID: ObjectIdentifier(otherContext))))
        XCTAssertFalse(allows(owner(containerID: ObjectIdentifier(otherContainer))))
        XCTAssertFalse(allows(owner(activationID: UUID())))
        XCTAssertFalse(allows(owner(sessionID: UUID())))
        XCTAssertFalse(allows(owner(studyMode: .tjRu)))
        XCTAssertFalse(allows(original, visitID: UUID()))
        XCTAssertFalse(allows(original, text: "cafe\u{0301}. Another sentence."))
        XCTAssertFalse(allows(original, text: "café. Edited sentence."))
        XCTAssertFalse(allows(original, mode: .ruEn))
        XCTAssertFalse(allows(original, repositoryID: ObjectIdentifier(otherRepository)))
        XCTAssertFalse(request.matches(owner: original, visit: nil, readerText: request.readerText,
            mode: request.mode, repositoryID: request.repositoryID))
    }

    func testSameTokenABAAndDuplicateCompletionCannotClaimAllowance() throws {
        var fence = SentenceExplanationAttemptFence()
        let mount = try XCTUnwrap(fence.begin())
        let firstA = try XCTUnwrap(fence.select(mount: mount, tokenID: "token-a"))
        let b = try XCTUnwrap(fence.select(mount: mount, tokenID: "token-b"))
        let finalA = try XCTUnwrap(fence.select(mount: mount, tokenID: "token-a"))
        XCTAssertNotEqual(firstA.id, finalA.id)
        var debits = 0
        for stale in [firstA, b] {
            if fence.claimCompletion(stale, tokenID: "token-a", authorityCurrent: true) { debits += 1 }
        }
        XCTAssertEqual(debits, 0)
        if fence.claimCompletion(finalA, tokenID: "token-a", authorityCurrent: true) { debits += 1 }
        if fence.claimCompletion(finalA, tokenID: "token-a", authorityCurrent: true) { debits += 1 }
        XCTAssertEqual(debits, 1)
    }

    func testGrammarRouteUsesExactAttemptRevisionAndRetiresPendingLookup() throws {
        var fence = SentenceExplanationAttemptFence()
        let mount = try XCTUnwrap(fence.begin())
        let beforeTap = fence.revision
        XCTAssertTrue(fence.allowsGrammar(mount: mount, attempt: nil, revision: beforeTap))
        let token = try XCTUnwrap(fence.select(mount: mount, tokenID: "a"))
        let atToken = fence.revision
        XCTAssertFalse(fence.allowsGrammar(mount: mount, attempt: nil, revision: beforeTap))
        XCTAssertTrue(fence.allowsGrammar(mount: mount, attempt: token, revision: atToken))
        fence.invalidateAttempt()
        XCTAssertFalse(fence.allows(token, tokenID: "a"))
        XCTAssertFalse(fence.claimCompletion(token, tokenID: "a", authorityCurrent: true))
        XCTAssertFalse(fence.allowsGrammar(mount: mount, attempt: token, revision: atToken))
        XCTAssertFalse(fence.allowsGrammar(mount: mount, attempt: nil, revision: beforeTap))
        XCTAssertTrue(fence.allowsGrammar(mount: mount, attempt: nil, revision: fence.revision))
        fence.retire()
        XCTAssertFalse(fence.allowsGrammar(mount: mount, attempt: nil, revision: fence.revision))
    }

    func testGrammarDepartureAndReturnRejectOldTokenAndSpeechControlEpochs() throws {
        var fence = SentenceExplanationAttemptFence()
        let mount = try XCTUnwrap(fence.begin())
        let preGrammar = fence.controlEpoch
        XCTAssertTrue(fence.allowsControl(mount: mount, epoch: preGrammar))
        let oldAttempt = try XCTUnwrap(fence.select(mount: mount, tokenID: "a"))

        fence.departOrReturn() // nil -> route
        let behindGrammar = fence.controlEpoch
        XCTAssertFalse(fence.allowsControl(mount: mount, epoch: preGrammar))
        XCTAssertFalse(fence.claimCompletion(oldAttempt, tokenID: "a", authorityCurrent: true))

        fence.departOrReturn() // route -> nil (native Back)
        let afterBack = fence.controlEpoch
        XCTAssertFalse(fence.allowsControl(mount: mount, epoch: preGrammar))
        XCTAssertFalse(fence.allowsControl(mount: mount, epoch: behindGrammar))
        XCTAssertTrue(fence.allowsControl(mount: mount, epoch: afterBack))
        let freshAttempt = try XCTUnwrap(fence.select(mount: mount, tokenID: "a"))
        XCTAssertTrue(fence.claimCompletion(freshAttempt, tokenID: "a", authorityCurrent: true))
        // Ordinary rapid token changes in one visible route remain usable.
        XCTAssertTrue(fence.allowsControl(mount: mount, epoch: afterBack))
        fence.retire()
        XCTAssertFalse(fence.allowsControl(mount: mount, epoch: afterBack))
    }

    func testRetiredOwnerOrVisitSuppressesCompletionAndNeverRemints() throws {
        var fence = SentenceExplanationAttemptFence()
        let mount = try XCTUnwrap(fence.begin())
        let pending = try XCTUnwrap(fence.select(mount: mount, tokenID: "a"))
        XCTAssertFalse(fence.claimCompletion(pending, tokenID: "a", authorityCurrent: false))
        XCTAssertFalse(fence.claimCompletion(pending, tokenID: "b", authorityCurrent: true))
        fence.retire()
        XCTAssertFalse(fence.allows(pending, tokenID: "a"))
        XCTAssertFalse(fence.claimCompletion(pending, tokenID: "a", authorityCurrent: true))
        XCTAssertNil(fence.begin())
        XCTAssertNil(fence.select(mount: mount, tokenID: "a"))

        var fresh = SentenceExplanationAttemptFence()
        let nextMount = try XCTUnwrap(fresh.begin())
        XCTAssertNotEqual(nextMount, mount)
        XCTAssertFalse(fresh.allows(pending, tokenID: "a"))
        let next = try XCTUnwrap(fresh.select(mount: nextMount, tokenID: "a"))
        XCTAssertTrue(fresh.claimCompletion(next, tokenID: "a", authorityCurrent: true))
    }
}
