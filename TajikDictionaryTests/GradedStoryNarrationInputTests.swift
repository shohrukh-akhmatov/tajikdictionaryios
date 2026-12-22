import Foundation
import XCTest
@testable import TajikDictionary

final class GradedStoryNarrationInputTests: XCTestCase {
    func testRetainsFinalSentenceBeyondOldPrefix() {
        let story = String(repeating: "Here is the story. ", count: 60) + "This is the final sentence."
        XCTAssertGreaterThan(story.count, 450)
        XCTAssertEqual(GradedStoryNarrationInput.completeText(story, voiceAvailable: true), story)
    }

    func testRequiresRegularDefaultUSVoiceFromInventory() {
        XCTAssertTrue(GradedStoryNarrationInput.permitsVoice(
            language: "en-US", isDefaultQuality: true, hasSpecialTraits: false
        ))
        XCTAssertFalse(GradedStoryNarrationInput.permitsVoice(
            language: "en-GB", isDefaultQuality: true, hasSpecialTraits: false
        ))
        XCTAssertFalse(GradedStoryNarrationInput.permitsVoice(
            language: "en-US", isDefaultQuality: false, hasSpecialTraits: false
        ))
        XCTAssertFalse(GradedStoryNarrationInput.permitsVoice(
            language: "en-US", isDefaultQuality: true, hasSpecialTraits: true
        ))
    }

    func testRejectsUnspokenTextWithoutClippingOrInventingVoice() {
        XCTAssertNil(GradedStoryNarrationInput.completeText("A real story.", voiceAvailable: false))
        XCTAssertNil(GradedStoryNarrationInput.completeText(" \n\t", voiceAvailable: true))
        let boundary = String(repeating: "😀", count: 2_048)
        XCTAssertEqual(GradedStoryNarrationInput.completeText(boundary, voiceAvailable: true), boundary)
        XCTAssertNil(GradedStoryNarrationInput.completeText(boundary + "a", voiceAvailable: true))
    }

    @MainActor
    func testNarrationOriginRejectsChangedVisitModeOwnerAndExactProseBytes() {
        let settings = NSObject()
        let context = NSObject()
        let container = NSObject()
        let activation = UUID()
        let session = UUID()
        let visit = UUID()
        let owner = WordGameMountedOwner(
            settingsID: ObjectIdentifier(settings), profileID: "learner",
            createdAtMs: 1, kind: .adult, activation: activation,
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)
        )
        let launch = WordGameLaunchOrigin(owner: owner, practiceSessionID: session, mode: .tjEn)
        func origin(_ launch: WordGameLaunchOrigin, _ visit: UUID, _ id: String, _ text: String) -> GradedStoryNarrationOrigin {
            .init(owner: launch, visit: visit, storyID: Array(id.utf8), prose: Array(text.utf8))
        }
        let expected = origin(launch, visit, "story", "caf\u{00E9}")
        XCTAssertEqual(expected, origin(launch, visit, "story", "caf\u{00E9}"))
        XCTAssertNotEqual(expected, origin(launch, UUID(), "story", "caf\u{00E9}"))
        XCTAssertNotEqual(expected, origin(launch, visit, "other", "caf\u{00E9}"))
        XCTAssertNotEqual(expected, origin(launch, visit, "story", "cafe\u{0301}"))
        XCTAssertNotEqual(expected, origin(.init(owner: owner, practiceSessionID: session, mode: .tjRu),
                                           visit, "story", "caf\u{00E9}"))
        XCTAssertNotEqual(expected, origin(.init(owner: owner, practiceSessionID: UUID(), mode: .tjEn),
                                           visit, "story", "caf\u{00E9}"))
        let restoredOwner = WordGameMountedOwner(
            settingsID: ObjectIdentifier(settings), profileID: "learner",
            createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container)
        )
        XCTAssertNotEqual(expected, origin(.init(owner: restoredOwner, practiceSessionID: session, mode: .tjEn),
                                           visit, "story", "caf\u{00E9}"))
    }
}
