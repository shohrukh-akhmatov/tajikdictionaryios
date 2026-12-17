#if DEBUG
import XCTest
@testable import TajikDictionary

final class TodayLearningPreviewTests: XCTestCase {
    private let expected = TodayCandidate.References(
        lessonID: "sample", storyID: "story", grammarItemID: "item"
    )

    private let fixture = """
    {
      "schema_version": 1, "status": "candidate", "active": false,
      "mode": "text_only", "audio_credit": false,
      "id": "sample", "story": "story", "grammar_item": "item",
      "forms": ["alpha", "beta"], "questions": ["a", "b", "c"],
      "reader": "R", "write": "W", "support_tg": "S", "review": "V",
      "recipe": {"guided":"G", "retry":"R", "continue":"C", "retrieve":"T"},
      "probe": {"delay_days":7, "prompt":"P", "conditions":"C"},
      "rubric": [
        {"score":0, "criterion":"A", "example":"X", "feedback":"F", "next":"guided"},
        {"score":1, "criterion":"B", "example":"X", "feedback":"F", "next":"retry"},
        {"score":2, "criterion":"C", "example":"X", "feedback":"F", "next":"continue", "alternative":"Z", "feedback_tg":"Намуна"}
      ]
    }
    """

    private func makeStory(title: String = "Test", text: String = "alpha") -> GradedStory {
        let questions = ["a", "b", "c"].map {
            GradedStoryQuestion(id: $0, prompt: "?", options: ["X", "Y"],
                                answerIndex: 1, explanation: "Y")
        }
        return GradedStory(id: "story", level: "A2", title: title, genre: "Test",
                           text: text, wordCount: 1, targetWords: [], questions: questions,
                           connectedSpeechNotes: [], tokens: [])
    }

    func testPreviewRejectsBlankTitleOrPassageWithoutSyntheticFallback() {
        let blankTitle = TodayPreviewCandidateInput(
            data: Data(fixture.utf8), expected: expected, vettedStories: [makeStory(title: " \n")]
        )
        XCTAssertNil(blankTitle.prompts)

        let blankPassage = TodayPreviewCandidateInput(
            data: Data(fixture.utf8), expected: expected, vettedStories: [makeStory(text: "\t ")]
        )
        XCTAssertNil(blankPassage.prompts)
    }

    @MainActor
    func testPreviewExposesVettedPromptsAndAcceptsBoundaryInit() throws {
        let input = TodayPreviewCandidateInput(
            data: Data(fixture.utf8), expected: expected, vettedStories: [makeStory()]
        )
        let prompts = try XCTUnwrap(input.prompts)
        XCTAssertEqual(prompts.title, "Test")
        XCTAssertEqual(prompts.passage, "alpha")
        XCTAssertEqual(prompts.reader, "R")
        XCTAssertEqual(prompts.write, "W")
        XCTAssertEqual(prompts.supportTg, "S")
        XCTAssertEqual(prompts.selfReview, .init(example: "X", feedbackTg: "Намуна"))

        let view = TodayLearningPreview(profileID: "adult", privateInput: input, privateAuthorization: { false })
        XCTAssertEqual(view.profileID, "adult")
        XCTAssertNotNil(view.privateInput?.prompts)
        XCTAssertEqual(view.privateAuthorization?(), false)
        XCTAssertEqual(input.candidateID, "sample")
        XCTAssertFalse(input.revision.isEmpty)
        XCTAssertEqual(input.revision, TodayPreviewCandidateInput(
            data: Data(fixture.utf8), expected: expected, vettedStories: [makeStory()]
        ).revision)
    }

    @MainActor
    func testPreviewDurableBarrierRequiresCommitAndPostWriteRecheckBeforeSelfReview() throws {
        let suite = "TodayLearningPreviewTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = SettingsStore(defaults: defaults)
        let input = TodayPreviewCandidateInput(
            data: Data(fixture.utf8), expected: expected, vettedStories: [makeStory()]
        )
        let prompts = try XCTUnwrap(input.prompts)
        let selfReview = try XCTUnwrap(prompts.selfReview)
        let scope = TodayFirstResponseScope(
            profileID: settings.activeProfileId,
            candidateID: input.candidateID,
            revision: input.revision
        )

        var response = TodayPrivateFirstResponse()
        // Extra authorization denied fails closed and keeps self-review locked.
        let denied = response.commitAndUnlock(
            "My answer",
            scope: scope,
            store: settings.todayLearningSlots,
            token: settings.currentActivationToken,
            extraAuthorization: { false }
        )
        XCTAssertEqual(denied, .rejected(.unauthorizedOrStaleToken))
        XCTAssertNil(response.first)
        response.revealSelfReview(selfReview)
        XCTAssertNil(response.revealedReview)

        // Authorized durable commit unlocks explicit self-review without auto-revealing it.
        let committed = response.commitAndUnlock(
            "My answer",
            scope: scope,
            store: settings.todayLearningSlots,
            token: settings.currentActivationToken,
            extraAuthorization: { true }
        )
        guard case .committed = committed else {
            return XCTFail("Expected committed outcome, got \(committed)")
        }
        XCTAssertEqual(response.first, "My answer")
        XCTAssertNil(response.revealedReview)
        response.revealSelfReview(selfReview)
        XCTAssertEqual(response.revealedReview, selfReview)
    }
}
#endif
