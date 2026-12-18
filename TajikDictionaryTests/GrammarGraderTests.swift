import XCTest
@testable import TajikDictionary

final class GrammarGraderTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    func testMatchesAllSharedGoldenVectors() throws {
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/grammar_grader_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 40)

        for entry in cases {
            let id = entry["id"] as? String ?? ""
            let typeWire = entry["type"] as? String ?? ""
            let type = try XCTUnwrap(GrammarItemType(rawValue: typeWire), "Unknown type for \(id)")
            let itemDict = try XCTUnwrap(entry["item"] as? [String: Any])
            let expected = try XCTUnwrap(entry["expectedCorrect"] as? Bool)

            let rawPairs = itemDict["pairs"] as? [[String]] ?? []
            let pairs = rawPairs.compactMap { p -> GrammarMatchPair? in
                p.count >= 2 ? GrammarMatchPair(left: p[0], right: p[1]) : nil
            }
            let item = GrammarItem(
                id: id,
                type: type,
                prompt: itemDict["prompt"] as? String ?? "",
                options: itemDict["options"] as? [String] ?? [],
                answer: type == .mcq ? itemDict["answer"] as? String : nil,
                boolAnswer: type == .trueFalse ? itemDict["answer"] as? Bool : nil,
                pairs: pairs,
                blanks: itemDict["blanks"] as? [[String]] ?? [],
                answers: (type == .transform || type == .orderWords || type == .errorCorrection)
                    ? (itemDict["answer"] as? [String] ?? [])
                    : [],
                tokens: itemDict["tokens"] as? [String] ?? [],
                error: itemDict["error"] as? String
            )

            let inputPairs = (entry["inputPairs"] as? [[String]] ?? []).compactMap { p -> (String, String)? in
                p.count >= 2 ? (p[0], p[1]) : nil
            }
            let result = GrammarGrader.grade(
                item: item,
                textInput: entry["input"] as? String ?? "",
                blankInputs: entry["inputBlanks"] as? [String] ?? [],
                pairInputs: inputPairs
            )
            XCTAssertEqual(result.isCorrect, expected, "Vector \(id) failed")
        }
    }

    func testLoadsCourseIndexAndLazyUnit() throws {
        let courseURL = Self.repoRootURL.appendingPathComponent("shared/dist/grammar_course.json")
        let repo = GrammarRepository(courseURL: courseURL)
        let index = try repo.loadIndex()
        XCTAssertEqual(index.levels.count, 7)
        XCTAssertEqual(index.units.count, 58)
        XCTAssertEqual(index.totalTopics, 233)
        XCTAssertEqual(index.totalItems, 5798)

        let unit = try XCTUnwrap(try repo.loadUnit(id: "A0-U01"))
        XCTAssertEqual(unit.topics.count, 4)
        XCTAssertNotNil(unit.review)
        XCTAssertNotNil(unit.unitTest)
    }

    func testPinnedP4FreeWriteSummaryIsUnscoredManualPractice() throws {
        let courseURL = Self.repoRootURL.appendingPathComponent("shared/dist/grammar_course.json")
        let repo = GrammarRepository(courseURL: courseURL)
        let unit = try XCTUnwrap(try repo.loadUnit(id: "A0-U01"))
        let topic = try XCTUnwrap(unit.topic(id: "A0-U01-T01"))
        let p4 = try XCTUnwrap(topic.practice.first(where: { $0.id == "A0-U01-T01-P4" }))
        XCTAssertEqual(p4.items.first?.id, "A0-U01-T01-P4-01")
        XCTAssertEqual(p4.items.first?.type, .freeWrite)

        let state = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: false,
            testScope: "practice",
            passMark: 0.75,
            items: p4.items,
            gradedItems: [:],
            priorConsecutiveFails: 0
        )
        XCTAssertEqual(state, .unscoredManualPractice(items: p4.items))

        let p1 = try XCTUnwrap(topic.practice.first(where: { $0.id == "A0-U01-T01-P1" }))
        let p1State = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: false,
            testScope: "practice",
            passMark: 0.75,
            items: p1.items,
            gradedItems: [0: true, 1: true, 2: false, 3: true],
            priorConsecutiveFails: 0
        )
        XCTAssertEqual(
            p1State,
            .scored(
                scorePct: 75,
                correctAuto: 3,
                totalAuto: 4,
                passThresholdPct: 75,
                passed: true,
                isTest: false,
                testScope: "practice",
                showContinueAnyway: false
            )
        )

        let topicTest = try XCTUnwrap(topic.test)
        XCTAssertEqual(topicTest.id, "A0-U01-T01-TEST")
        XCTAssertEqual(topicTest.passMark, 0.8)
        XCTAssertEqual(topicTest.items.count, 6)
        let testState = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: true,
            testScope: topicTest.scope,
            passMark: topicTest.passMark,
            items: topicTest.items,
            gradedItems: [0: true, 1: true, 2: true, 3: true, 4: true, 5: false],
            priorConsecutiveFails: 0
        )
        XCTAssertEqual(
            testState,
            .scored(
                scorePct: 83,
                correctAuto: 5,
                totalAuto: 6,
                passThresholdPct: 80,
                passed: true,
                isTest: true,
                testScope: "topic",
                showContinueAnyway: false
            )
        )
    }

    func testEvaluateSummaryScoredPassFailAndContinueAnywayThreshold() {
        let items = (0..<5).map { idx in
            GrammarItem(
                id: "A0-U01-T01-TEST-0\(idx + 1)",
                type: .mcq,
                prompt: "Prompt \(idx + 1)"
            )
        }

        let passedState = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: true,
            testScope: "topic",
            passMark: 0.8,
            items: items,
            gradedItems: [0: true, 1: true, 2: true, 3: true, 4: false],
            priorConsecutiveFails: 1
        )
        XCTAssertEqual(
            passedState,
            .scored(
                scorePct: 80,
                correctAuto: 4,
                totalAuto: 5,
                passThresholdPct: 80,
                passed: true,
                isTest: true,
                testScope: "topic",
                showContinueAnyway: false
            )
        )

        let firstFailState = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: true,
            testScope: "topic",
            passMark: 0.8,
            items: items,
            gradedItems: [0: true, 1: true, 2: true, 3: false, 4: false],
            priorConsecutiveFails: 0
        )
        XCTAssertEqual(
            firstFailState,
            .scored(
                scorePct: 60,
                correctAuto: 3,
                totalAuto: 5,
                passThresholdPct: 80,
                passed: false,
                isTest: true,
                testScope: "topic",
                showContinueAnyway: false
            )
        )

        let secondFailState = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: true,
            testScope: "topic",
            passMark: 0.8,
            items: items,
            gradedItems: [0: true, 1: true, 2: true, 3: false, 4: false],
            priorConsecutiveFails: 1
        )
        XCTAssertEqual(
            secondFailState,
            .scored(
                scorePct: 60,
                correctAuto: 3,
                totalAuto: 5,
                passThresholdPct: 80,
                passed: false,
                isTest: true,
                testScope: "topic",
                showContinueAnyway: true
            )
        )
    }

    func testEvaluateSummaryMixedGradedAndManualSessionCountsOnlyAutoGraded() {
        let items = [
            GrammarItem(id: "MIX-1", type: .mcq, prompt: "Choose one"),
            GrammarItem(id: "MIX-2", type: .gapFill, prompt: "Fill blank"),
            GrammarItem(
                id: "MIX-3",
                type: .freeWrite,
                prompt: "Write 3 sentences",
                minWords: 12,
                modelAnswers: ["I am Farrukh."],
                rubric: ["Uses I am"]
            ),
        ]

        let state = evaluateGrammarExerciseSummary(
            finished: true,
            isTest: false,
            testScope: "practice",
            passMark: 0.75,
            items: items,
            gradedItems: [0: true, 1: false],
            priorConsecutiveFails: 0
        )
        XCTAssertEqual(
            state,
            .scored(
                scorePct: 50,
                correctAuto: 1,
                totalAuto: 2,
                passThresholdPct: 75,
                passed: false,
                isTest: false,
                testScope: "practice",
                showContinueAnyway: false
            )
        )
    }

    func testEvaluateSummaryFailClosedGuards() {
        let validManual = GrammarItem(
            id: "A0-U01-T01-P4-01",
            type: .freeWrite,
            prompt: "Write 3 sentences using I am / I'm.",
            minWords: 12,
            modelAnswers: ["I am Farrukh."],
            rubric: ["Uses I am or I'm correctly"]
        )

        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: false,
                isTest: false,
                testScope: "practice",
                passMark: 0.75,
                items: [validManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .notFinished
        )

        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: false,
                testScope: "practice",
                passMark: 0.75,
                items: [],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )

        let blankIdManual = GrammarItem(
            id: "   ",
            type: .freeWrite,
            prompt: "Valid prompt"
        )
        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: false,
                testScope: "practice",
                passMark: 0.75,
                items: [blankIdManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )

        let blankPromptManual = GrammarItem(
            id: "A0-U01-T01-P4-01",
            type: .freeWrite,
            prompt: " \n "
        )
        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: false,
                testScope: "practice",
                passMark: 0.75,
                items: [blankPromptManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )

        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: false,
                testScope: "unit_review",
                passMark: 0.75,
                items: [validManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )

        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: true,
                testScope: "topic",
                passMark: 0.8,
                items: [validManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )

        XCTAssertEqual(
            evaluateGrammarExerciseSummary(
                finished: true,
                isTest: true,
                testScope: "practice",
                passMark: 0.75,
                items: [validManual],
                gradedItems: [:],
                priorConsecutiveFails: 0
            ),
            .invalid
        )
    }
}
