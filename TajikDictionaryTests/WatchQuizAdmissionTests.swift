import Foundation
import XCTest
@testable import TajikDictionary

final class WatchQuizAdmissionTests: XCTestCase {
    private func questions() throws -> [MediaQuestion] {
        try JSONDecoder().decode([MediaQuestion].self, from: Data("""
            [
              {
                "id": "choice", "sequence_no": 1, "skill_focus": "meaning",
                "question_type": "multiple_choice", "segment_start_ms": 0, "segment_end_ms": 1000,
                "prompt": "Was the door open?", "options": ["Open", "Closed"], "answer": "Open"
              },
              {
                "id": "typed", "sequence_no": 2, "skill_focus": "meaning",
                "question_type": "gap_fill", "segment_start_ms": 1000, "segment_end_ms": 2000,
                "prompt": "The room was ___.", "blanks": [["quiet", "silent"]]
              }
            ]
            """.utf8))
    }

    func testRejectsEmptyPartialBlankUnrelatedAndAlreadySubmittedAnswers() throws {
        let lessonQuestions = try questions()
        let complete = ["choice": "Open", "typed": "silent"]

        XCTAssertFalse(WatchQuizAdmission.canSubmit(questions: [], answers: complete, alreadySubmitted: false))
        for answers in [
            [:], ["choice": "Open"], ["choice": "Open", "typed": ""],
            ["choice": "Open", "typed": " \t\n\u{00a0}"], ["choice": "Open", "other": "silent"]
        ] {
            XCTAssertFalse(WatchQuizAdmission.canSubmit(
                questions: lessonQuestions, answers: answers, alreadySubmitted: false
            ))
        }
        XCTAssertFalse(WatchQuizAdmission.canSubmit(
            questions: lessonQuestions, answers: complete, alreadySubmitted: true
        ))
    }

    func testAdmitsEveryAnsweredQuestionWithoutChangingExistingScoring() throws {
        let lessonQuestions = try questions()
        let correctWithAlternative = ["choice": "Open", "typed": "  SILENT  "]
        let wrongButComplete = ["choice": "Closed", "typed": "loud"]

        for answers in [correctWithAlternative, wrongButComplete] {
            XCTAssertTrue(WatchQuizAdmission.canSubmit(
                questions: lessonQuestions, answers: answers, alreadySubmitted: false
            ))
        }
        XCTAssertTrue(lessonQuestions.allSatisfy { $0.answer.matches(correctWithAlternative[$0.id] ?? "") })
        XCTAssertFalse(lessonQuestions.contains { $0.answer.matches(wrongButComplete[$0.id] ?? "") })
    }

    func testRejectsBlankDuplicateAndCanonicallyEquivalentQuestionIDs() throws {
        func decoded(_ ids: [String]) throws -> [MediaQuestion] {
            let questionObjects = ids.enumerated().map { index, id -> [String: Any] in
                [
                    "id": id, "sequence_no": index + 1, "skill_focus": "meaning",
                    "question_type": "multiple_choice", "segment_start_ms": 0,
                    "segment_end_ms": 1000, "prompt": "Was the door open?",
                    "options": ["Open", "Closed"], "answer": "Open"
                ]
            }
            return try JSONDecoder().decode(
                [MediaQuestion].self, from: JSONSerialization.data(withJSONObject: questionObjects)
            )
        }

        let equivalent = ["caf\u{00E9}", "cafe\u{0301}"]
        XCTAssertEqual(equivalent[0], equivalent[1])
        for ids in [["", "other"], [" \t\n\u{00a0}", "other"], ["same", "same"], equivalent] {
            let malformed = try decoded(ids)
            var answers: [String: String] = [:]
            for id in ids { answers[id] = "Open" }
            XCTAssertFalse(WatchQuizAdmission.hasValidQuestionIDs(malformed))
            XCTAssertFalse(WatchQuizAdmission.canSubmit(
                questions: malformed, answers: answers, alreadySubmitted: false
            ))
        }

        let valid = try decoded(["choice", "typed"])
        XCTAssertTrue(WatchQuizAdmission.hasValidQuestionIDs(valid))
        XCTAssertTrue(WatchQuizAdmission.canSubmit(
            questions: valid, answers: ["choice": "Open", "typed": "Open"], alreadySubmitted: false
        ))
    }

    func testQuizOwnerAndRevisionDenyStaleVisitRoleModeAndSession() throws {
        let questions = try questions()
        let lesson = MediaLesson(id: "watch", seriesId: "series", sequenceNo: 1, kind: "audio",
                                 title: "Title", objective: "Objective", cefrLevel: "A2",
                                 durationSec: 9, hlsUrl: nil, audioOnlyUrl: "offline.mp3",
                                 cues: [], questions: questions)
        let settingsToken = NSObject()
        let contextToken = NSObject()
        let containerToken = NSObject()
        let visit = UUID()
        let activation = UUID()
        let session = UUID()
        let revision = UUID()

        func origin(visitID: UUID? = nil, kind: ProfileKind = .adult, mode: DictionaryMode = .tjEn,
                    sessionID: UUID? = nil, activationID: UUID? = nil) -> WatchQuizOrigin {
            let currentActivation = activationID ?? activation
            let transcript = WatchTranscriptOrigin(visit: visitID ?? visit, lesson: lesson, profileID: Array("learner".utf8),
                                                   profileCreatedAtMs: 10, profileActivation: currentActivation,
                                                   containerID: ObjectIdentifier(containerToken))
            let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settingsToken), profileID: "learner",
                                             createdAtMs: 10, kind: kind, activation: currentActivation,
                                             contextID: ObjectIdentifier(contextToken),
                                             containerID: ObjectIdentifier(containerToken))
            return WatchQuizOrigin(
                transcript: transcript,
                learner: WordGameLaunchOrigin(owner: owner, practiceSessionID: sessionID ?? session, mode: mode)
            )
        }

        let current = origin()
        func owns(_ rendered: WatchQuizOrigin?, adopted: WatchQuizOrigin?, observed: WatchQuizOrigin?,
                  renderedRevision: UUID? = nil, currentRevision: UUID? = nil) -> Bool {
            WatchQuizAdmission.ownsAction(from: rendered, revision: renderedRevision ?? revision, adopted: adopted,
                                          current: observed, currentRevision: currentRevision ?? revision)
        }

        XCTAssertTrue(owns(current, adopted: current, observed: current))
        XCTAssertFalse(owns(current, adopted: nil, observed: current))
        XCTAssertFalse(owns(current, adopted: current, observed: nil))
        XCTAssertFalse(owns(nil, adopted: current, observed: current))
        for changed in [
            origin(visitID: UUID()), origin(kind: .child), origin(mode: .tjRu),
            origin(sessionID: UUID()), origin(activationID: UUID())
        ] {
            XCTAssertFalse(owns(current, adopted: current, observed: changed))
            XCTAssertFalse(owns(current, adopted: changed, observed: changed))
        }
        // Even if the observed authority returns to the same value after a
        // reconciled transition, the old rendered callback has been retired.
        XCTAssertFalse(owns(current, adopted: current, observed: current, currentRevision: UUID()))
        XCTAssertFalse(owns(current, adopted: current, observed: current, renderedRevision: UUID()))
    }
}
