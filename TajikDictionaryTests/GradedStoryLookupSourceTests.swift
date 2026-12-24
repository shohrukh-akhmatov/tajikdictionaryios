import Foundation
import XCTest
@testable import TajikDictionary

final class GradedStoryLookupSourceTests: XCTestCase {
    func testOriginalBrowseReceiptNeverAdmitsReplacementMountOrRepository() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
            practiceSessionID: UUID(), mode: .tjEn)
        let restored = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: owner.owner.settingsID,
            profileID: owner.owner.profileID, createdAtMs: owner.owner.createdAtMs, kind: owner.owner.kind,
            activation: UUID(), contextID: owner.owner.contextID, containerID: owner.owner.containerID),
            practiceSessionID: owner.practiceSessionID, mode: owner.mode)
        let repoID = ObjectIdentifier(repository)
        let receipt = GradedReaderLaunchReceipt(id: UUID(), owner: owner, readerVisit: UUID(), repositoryID: repoID)
        XCTAssertTrue(receipt.admits(owner: owner, repositoryID: repoID))
        XCTAssertFalse(receipt.admits(owner: restored, repositoryID: repoID))
        XCTAssertFalse(receipt.admits(owner: nil, repositoryID: repoID))
        XCTAssertFalse(receipt.admits(owner: owner, repositoryID: nil))
    }

    func testLookupRejectsRetiredStoryVisitGenerationAndInputEvenAfterABA() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameLaunchOrigin(owner: WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .child, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)),
            practiceSessionID: UUID(), mode: .tjEn)
        let launch = UUID(), visit = UUID(), generation = UUID(), repoID = ObjectIdentifier(repository)
        let source = GradedStoryLookupSource(launchID: launch, owner: owner, storyVisit: visit,
            generation: generation, storyID: Array("story".utf8), prose: Array("Private test prose".utf8),
            word: Array("café".utf8), repositoryID: repoID, mode: .tjEn)
        func matches(launchID: UUID? = launch, ownerNow: WordGameLaunchOrigin? = owner,
                     visitNow: UUID = visit, generationNow: UUID = generation,
                     storyNow: String? = "story", proseNow: String? = "Private test prose",
                     wordNow: String? = "café", repositoryNow: ObjectIdentifier? = repoID,
                     modeNow: DictionaryMode = .tjEn, foreground: Bool = true, phraseMode: Bool = false) -> Bool {
            source.matches(launchID: launchID, owner: ownerNow, storyVisit: visitNow, generation: generationNow,
                storyID: storyNow, prose: proseNow, word: wordNow, repositoryID: repositoryNow,
                mode: modeNow, foreground: foreground, phraseMode: phraseMode)
        }
        XCTAssertTrue(matches()) // Current child may read locally; G5 disallows saved-word writes.
        XCTAssertFalse(matches(launchID: UUID()))
        XCTAssertFalse(matches(ownerNow: nil))
        XCTAssertFalse(matches(visitNow: UUID()))
        XCTAssertFalse(matches(generationNow: UUID()))
        XCTAssertFalse(matches(storyNow: "other"))
        XCTAssertFalse(matches(proseNow: "Different prose"))
        XCTAssertFalse(matches(wordNow: "cafe\u{301}"))
        XCTAssertFalse(matches(repositoryNow: nil))
        XCTAssertFalse(matches(modeNow: .tjRu))
        XCTAssertFalse(matches(foreground: false))
        XCTAssertFalse(matches(phraseMode: true))
    }
}
