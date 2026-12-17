import XCTest
@testable import TajikDictionary

final class TodayCandidateTests: XCTestCase {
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
        {"score":2, "criterion":"C", "example":"X", "feedback":"F", "next":"continue", "alternative":"Z"}
      ]
    }
    """

    private var story: GradedStory {
        let questions = ["a", "b", "c"].map {
            GradedStoryQuestion(id: $0, prompt: "?", options: ["X", "Y"],
                                answerIndex: 1, explanation: "Y")
        }
        return GradedStory(id: "story", level: "A2", title: "Test", genre: "Test",
                           text: "alpha", wordCount: 1, targetWords: [], questions: questions,
                           connectedSpeechNotes: [], tokens: [])
    }

    private func decode(_ json: String, stories: [GradedStory]? = nil) throws -> TodayCandidate {
        try TodayCandidate.decode(Data(json.utf8), expected: expected, stories: stories ?? [story])
    }

    func testResolvesBundledQuestions() throws {
        let candidate = try decode(fixture)
        XCTAssertEqual(candidate.questions.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(candidate.questions.first?.answerIndex, 1)
        XCTAssertEqual(candidate.supportTg, "S")
        XCTAssertEqual(candidate.probe.delayDays, 7)
        XCTAssertEqual(candidate.rubric.map(\.score), [0, 1, 2])
    }

    #if DEBUG
    func testPrivateFirstResponseIsBoundedImmutableAndStartsEmpty() {
        var response = TodayPrivateFirstResponse()
        XCTAssertNil(response.first)
        XCTAssertFalse(response.submit("  \n"))
        XCTAssertFalse(response.submit(String(repeating: "😀", count: 1_001)))
        let valid = String(repeating: "😀", count: 1_000)
        XCTAssertFalse(response.submit("  " + valid))
        XCTAssertTrue(response.submit(valid))
        XCTAssertEqual(response.first, valid)
        XCTAssertFalse(response.submit("replacement"))
        XCTAssertEqual(response.first, valid)
        var fresh = TodayPrivateFirstResponse()
        XCTAssertNil(fresh.first)
        XCTAssertTrue(fresh.submit("  original  "))
        XCTAssertEqual(fresh.first, "  original  ")
    }

    func testPrivateDraftRejectsOversizeWithoutTruncatingAndClearsOnValidEdit() {
        var draft = TodayPrivateDraft()
        let max = String(repeating: "😀", count: 1_000)
        draft.edit(max)
        XCTAssertEqual(draft.text, max)
        XCTAssertFalse(draft.exceededLimit)
        draft.edit(max + "a")
        XCTAssertEqual(draft.text, max)
        XCTAssertTrue(draft.exceededLimit)
        XCTAssertFalse(draft.canSubmit)
        draft.edit("replacement")
        XCTAssertEqual(draft.text, "replacement")
        XCTAssertFalse(draft.exceededLimit)
        XCTAssertFalse(TodayPrivateDraft().exceededLimit)
    }

    func testOptionalTajikSelfReviewRequiresValidNoteAndExplicitPostSubmitReveal() throws {
        func prompts(_ value: Any, malformedEarlier: Bool = false) throws -> TodayPreviewCandidateInput.Prompts? {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
            var rubric = try XCTUnwrap(json["rubric"] as? [[String: Any]])
            rubric[2]["feedback_tg"] = value
            if malformedEarlier { rubric[0]["feedback_tg"] = false }
            json["rubric"] = rubric
            let data = try JSONSerialization.data(withJSONObject: json)
            return TodayPreviewCandidateInput(data: data, expected: expected, vettedStories: [story]).prompts
        }
        for invalid in [" ", 1, NSNull()] as [Any] {
            let opening = try XCTUnwrap(try prompts(invalid))
            XCTAssertNil(opening.selfReview)
        }

        XCTAssertNil(try XCTUnwrap(try prompts("Намуна", malformedEarlier: true)).selfReview)
        let authored = try XCTUnwrap(try prompts("Намуна")?.selfReview)
        XCTAssertEqual(authored.example, "X")
        XCTAssertEqual(authored.feedbackTg, "Намуна")
        var session = TodayPrivateFirstResponse()
        session.revealSelfReview(authored)
        XCTAssertNil(session.revealedReview)
        XCTAssertTrue(session.submit("Unaided"))
        XCTAssertNil(session.revealedReview)
        session.revealSelfReview(nil)
        XCTAssertNil(session.revealedReview)
        session.revealSelfReview(authored)
        XCTAssertEqual(session.revealedReview, authored)
        XCTAssertEqual(session.first, "Unaided")
    }

    func testPrivatePreviewOnlyExposesVerifiedPrompts() {
        let valid = TodayPreviewCandidateInput(data: Data(fixture.utf8), expected: expected,
                                               vettedStories: [story])
        XCTAssertEqual(valid.prompts?.reader, "R")
        XCTAssertEqual(valid.prompts?.passage, "alpha")
        XCTAssertEqual(valid.prompts?.write, "W")
        XCTAssertEqual(valid.prompts?.supportTg, "S")
        let oversized = TodayPreviewCandidateInput(data: Data(repeating: 32, count: 32_769),
                                                   expected: expected, vettedStories: [story])
        XCTAssertNil(oversized.prompts)

        let wrongReferences = TodayCandidate.References(lessonID: "other", storyID: "story", grammarItemID: "item")
        let wrong = TodayPreviewCandidateInput(data: Data(fixture.utf8), expected: wrongReferences,
                                               vettedStories: [story])
        XCTAssertNil(wrong.prompts)

        let active = fixture.replacingOccurrences(of: #""active": false"#, with: #""active": true"#)
        XCTAssertNotEqual(active, fixture)
        let invalid = TodayPreviewCandidateInput(data: Data(active.utf8), expected: expected,
                                                 vettedStories: [story])
        XCTAssertNil(invalid.prompts)
    }
    #endif

    func testRejectsInvalidDocuments() throws {
        for json in ["{", "{}", "null"] {
            XCTAssertThrowsError(try decode(json))
        }
        let data = Data(fixture.utf8)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let invalid: [String: [Any]] = [
            "schema_version": [0, 2, "1", true], "status": ["live"],
            "active": [true, 0], "mode": ["audio"], "audio_credit": [true, "false"],
            "id": ["other", ""], "story": ["other"], "grammar_item": ["other"],
            "questions": [["a", "b"], ["a", "b", "c", "d"], ["a", "a", "c"],
                          ["a", "b", "unknown"], ["b", "a", "c"]],
            "forms": [["alpha", " "], ["alpha", "alpha"]], "reader": [" "],
            "recipe": [[:]], "probe": [[:]], "rubric": [[]]
        ]
        for key in original.keys {
            var changed = original
            changed.removeValue(forKey: key)
            let missing = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try TodayCandidate.decode(missing, expected: expected, stories: [story]), key)
            for value in invalid[key] ?? [] {
                changed[key] = value
                let bad = try JSONSerialization.data(withJSONObject: changed)
                XCTAssertThrowsError(try TodayCandidate.decode(bad, expected: expected, stories: [story]), key)
            }
        }
    }

    func testProbeAndRubricBounds() {
        for (field, replacements) in [
            (#""delay_days":7"#, [#""delay_days":6"#, #""delay_days":8"#]),
            (#""score":2"#, [#""score":1"#, #""score":3"#]),
            (#""score":0"#, [#""score":-1"#]),
            (#""next":"retry""#, [#""next":"guided""#, #""next":"unknown""#]),
            (#""alternative":"Z""#, [#""alternative":" ""#, #""other":"Z""#]),
            (#""prompt":"P""#, [#""prompt":" ""#])
        ] {
            for replacement in replacements {
                let bad = fixture.replacingOccurrences(of: field, with: replacement)
                XCTAssertNotEqual(bad, fixture)
                XCTAssertThrowsError(try decode(bad))
            }
        }
    }

    func testRejectsMissingAmbiguousOrInvalidReader() {
        XCTAssertThrowsError(try decode(fixture, stories: []))
        XCTAssertThrowsError(try decode(fixture, stories: [story, story]))
        var changed = story
        changed.level = "B1"
        XCTAssertThrowsError(try decode(fixture, stories: [changed]))
        changed = story
        changed.questions[2].id = "a"
        XCTAssertThrowsError(try decode(fixture, stories: [changed]))
        changed = story
        changed.questions[0].answerIndex = 2
        XCTAssertThrowsError(try decode(fixture, stories: [changed]))
    }
}
