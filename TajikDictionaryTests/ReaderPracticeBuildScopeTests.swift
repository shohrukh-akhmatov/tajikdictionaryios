import Foundation
import XCTest
@testable import TajikDictionary

final class ReaderPracticeBuildScopeTests: XCTestCase {
    func testPassageCandidatesIncludeShortWordsAndDoNotInferKnowledge() {
        XCTAssertEqual(ReaderPracticeTokens.candidates(in: "I, am! I ... 42 cat café cafe"),
                       ["I", "am", "cat", "café", "cafe"])
        XCTAssertEqual(ReaderPracticeTokens.candidates(in: "Ҳафта ҳафта хафта"),
                       ["Ҳафта", "хафта"])
        XCTAssertEqual(ReaderPracticeTokens.candidates(in: "… 42 !"), [])
        XCTAssertEqual(ReaderPracticeTokens.candidates(in: (0..<100).map { "word\($0)" }.joined(separator: " ")).count, 60)
    }

    func testPracticeSpellingRejectsNormalizedHomographAliases() {
        XCTAssertTrue(ReaderPracticeTokens.sameSpelling("Ҳафта", "ҳафта"))
        XCTAssertFalse(ReaderPracticeTokens.sameSpelling("ҳафта", "хафта"))
        XCTAssertFalse(ReaderPracticeTokens.sameSpelling("café", "cafe"))
        XCTAssertFalse(ReaderPracticeTokens.sameSpelling("don't", "don’t"))
    }

    func testDraftRejectsOldGenerationOwnerModeTextAndPendingReceipt() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "a", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
            practiceSessionID: UUID(), mode: .tjEn)
        let generation = UUID()
        let visit = UUID()
        let scope = ReaderPracticeBuildScope(generation: generation, sourceVisit: visit, owner: owner,
            repositoryID: ObjectIdentifier(repository), text: "text", mode: .tjEn)
        let repoID = ObjectIdentifier(repository)
        XCTAssertTrue(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: UUID(), sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false)) // A→B→A has a new generation
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: nil, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: nil,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "other", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjRu, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: true, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: true))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: nil, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: UUID(), owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: true, pendingReceipt: false, cancelled: false))
        XCTAssertFalse(scope.matches(generation: generation, sourceVisit: visit, owner: owner, repositoryID: repoID,
            text: "text", mode: .tjEn, visible: false, pendingReceipt: false, cancelled: false))
    }

    func testPrivateBodyMasksSameProfileReplacementAndUnresolvedOwner() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), replacementContainer = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "a",
            createdAtMs: 1, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container))
        let replaced = WordGameMountedOwner(settingsID: owner.settingsID, profileID: owner.profileID,
            createdAtMs: owner.createdAtMs, kind: owner.kind, activation: UUID(), contextID: owner.contextID,
            containerID: ObjectIdentifier(replacementContainer))
        XCTAssertEqual(ReaderPrivateText.visible("private", owner: owner, currentOwner: owner, fallback: "public"), "private")
        XCTAssertEqual(ReaderPrivateText.visible("private", owner: owner, currentOwner: replaced, fallback: "public"), "public")
        XCTAssertEqual(ReaderPrivateText.visible("private", owner: owner, currentOwner: nil, fallback: "public"), "public")
        XCTAssertEqual(ReaderPrivateText.visible("public sample", owner: nil, currentOwner: nil, fallback: "public"), "public sample")
        XCTAssertFalse(ReaderPrivateText.shouldDiscard(owner: owner, currentOwner: nil))
        XCTAssertFalse(ReaderPrivateText.shouldDiscard(owner: owner, currentOwner: owner))
        XCTAssertTrue(ReaderPrivateText.shouldDiscard(owner: owner, currentOwner: replaced))
    }

    func testGenericWordLookupNeedsExactSourceAndForeground() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "a", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
            practiceSessionID: UUID(), mode: .tjEn)
        let repoID = ObjectIdentifier(repository), generation = UUID(), visit = UUID()
        let source = ReaderWordLookupSource(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: visit)
        XCTAssertTrue(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: nil, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: UUID(), sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: visit, foreground: false))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "other", mode: .tjEn, generation: generation, sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: nil, text: "private", mode: .tjEn, generation: generation, sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjRu, generation: generation, sourceVisit: visit, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: nil, foreground: true))
        XCTAssertFalse(source.matches(owner: owner, repositoryID: repoID, text: "private", mode: .tjEn, generation: generation, sourceVisit: UUID(), foreground: true))
    }
}
