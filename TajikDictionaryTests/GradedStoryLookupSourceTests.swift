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

    func testAdmittedPublicGuestGetsOnlyReadOnlyLookupAuthority() {
        let settings = NSObject(), context = NSObject(), repository = NSObject(), otherRepo = NSObject()
        let local = WordGameLaunchOrigin(owner: .init(settingsID: ObjectIdentifier(settings),
            profileID: "fixture", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(context)),
            practiceSessionID: UUID(), mode: .tjEn)
        let original = GradedReaderPublicLaunchReceipt(id: UUID(), owner: local,
            readerVisit: UUID(), parentVisit: UUID(), repositoryID: ObjectIdentifier(repository))
        let replacement = GradedReaderPublicLaunchReceipt(id: UUID(), owner: local,
            readerVisit: original.readerVisit, parentVisit: original.parentVisit, repositoryID: original.repositoryID)
        func admit(mounted: GradedReaderPublicLaunchReceipt? = nil, missingMount: Bool = false,
                   owner: WordGameLaunchOrigin? = nil, ownerMissing: Bool = false,
                   repo: ObjectIdentifier? = nil, mode: DictionaryMode = .tjEn,
                   registeredAbsent: Bool = true, foreground: Bool = true, catalog: Bool = true) -> GradedStoryWordLookupAuthority? {
            GradedStoryWordLookupAuthority.publicGuest(original: original,
                mounted: missingMount ? nil : (mounted ?? original), registeredLaunchAbsent: registeredAbsent,
                owner: ownerMissing ? nil : (owner ?? local), repositoryID: repo ?? original.repositoryID,
                mode: mode, foreground: foreground, catalogConfirmed: catalog)
        }
        let authority = admit()
        XCTAssertEqual(authority?.launchID, original.id)
        XCTAssertEqual(authority?.owner, local)
        XCTAssertEqual(authority?.publicReadOnly, true)
        XCTAssertNil(admit(mounted: replacement))
        XCTAssertNil(admit(missingMount: true))
        XCTAssertNil(admit(ownerMissing: true))
        XCTAssertNil(admit(repo: ObjectIdentifier(otherRepo)))
        XCTAssertNil(admit(mode: .tjRu))
        XCTAssertNil(admit(registeredAbsent: false))
        XCTAssertNil(admit(foreground: false))
        XCTAssertNil(admit(catalog: false))
        var rebound = local
        rebound = .init(owner: local.owner, practiceSessionID: UUID(), mode: local.mode)
        XCTAssertNil(admit(owner: rebound))

        let visit = UUID(), generation = UUID()
        let source = GradedStoryLookupSource(launchID: original.id, owner: local, storyVisit: visit,
            generation: generation, storyID: Array("story".utf8), prose: Array("Public story".utf8),
            word: Array("Public".utf8), repositoryID: original.repositoryID, mode: local.mode, publicReadOnly: true)
        XCTAssertTrue(source.matches(launchID: original.id, owner: local, storyVisit: visit,
            generation: generation, storyID: "story", prose: "Public story", word: "Public",
            repositoryID: original.repositoryID, mode: local.mode, foreground: true, phraseMode: false, publicReadOnly: true))
        XCTAssertFalse(source.matches(launchID: original.id, owner: local, storyVisit: visit,
            generation: generation, storyID: "story", prose: "Public story", word: "Public",
            repositoryID: original.repositoryID, mode: local.mode, foreground: true, phraseMode: false))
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
