import XCTest
@testable import TajikDictionary

final class GrammarGraderTests: XCTestCase {
    func testMatchesAllSharedGoldenVectors() throws {
        let url = try PortableXCTestResources.vector("grammar_grader_vectors", ext: "json")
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

    func testActualDilnozaUnitQuestionIsEditableFullSentenceOnly() throws {
        let courseURL = try PortableXCTestResources.app("grammar_course", ext: "json")
        let repo = GrammarRepository(courseURL: courseURL)
        let unit = try XCTUnwrap(try repo.loadUnit(id: "A0-U02"))
        let item = try XCTUnwrap(unit.unitTest?.items.first(where: { $0.id == "A0-U02-UNIT-TEST-02" }))
        XCTAssertEqual(item.type, .errorCorrection)
        XCTAssertTrue(item.options.isEmpty)
        XCTAssertEqual(GrammarExerciseAnswerInput.initialText(for: item), "Dilnoza is engineer in Tashkent.")
        XCTAssertFalse(GrammarGrader.grade(item: item, textInput: GrammarExerciseAnswerInput.initialText(for: item)).isCorrect)
        XCTAssertFalse(GrammarExerciseAnswerInput.correctionReady(item: item, input: item.prompt))
        XCTAssertFalse(GrammarExerciseAnswerInput.correctionReady(item: item, input: "  "))
        XCTAssertFalse(GrammarExerciseAnswerInput.correctionReady(item: item, input: "  " + item.prompt + "  "))
        XCTAssertTrue(GrammarExerciseAnswerInput.correctionReady(item: item, input: "Dilnoza is an engineer in Tashkent."))
        for answer in ["Dilnoza is an engineer in Tashkent.", "DILNOZA IS AN ENGINEER IN TASHKENT", "  Dilnoza is an engineer in Tashkent!  "] {
            let result = GrammarGrader.grade(item: item, textInput: answer)
            XCTAssertTrue(result.isCorrect, answer)
            XCTAssertEqual(result.expectedDisplay, "Dilnoza is an engineer in Tashkent.")
        }
        for answer in ["is an engineer", "is engineer", "is a engineer", "a engineer", "an", "an engineer", "engineer", "Dilnoza is engineer in Tashkent.", "Dilnoza is an engineer"] {
            XCTAssertFalse(GrammarGrader.grade(item: item, textInput: answer).isCorrect, answer)
        }
        for type in [GrammarItemType.mcq, .trueFalse, .match, .gapFill, .transform, .orderWords, .freeWrite] {
            let other = GrammarItem(id: "other", type: type, prompt: "Other")
            XCTAssertEqual(GrammarExerciseAnswerInput.initialText(for: other), "")
        }
    }


    func testOrderWordsPunctuationMatchesOnlyConstructibleAnswers() throws {
        let url = try PortableXCTestResources.app("grammar_course", ext: "json")
        let repo = GrammarRepository(courseURL: url)
        let commaUnit = try XCTUnwrap(try repo.loadUnit(id: "A2-U01"))
        let commaItem = try XCTUnwrap(commaUnit.unitTest?.items.first(where: { $0.id == "A2-U01-UNIT-TEST-12" }))
        XCTAssertTrue(GrammarGrader.grade(item: commaItem, textInput: "before Aziz left home , he called his mother .").isCorrect)
        XCTAssertTrue(GrammarGrader.grade(item: commaItem, textInput: "Before Aziz left home, he called his mother.").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: commaItem, textInput: "before Aziz left home he called his mother .").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: commaItem, textInput: "before Aziz left , home he called his mother .").isCorrect)

        let semicolonUnit = try XCTUnwrap(try repo.loadUnit(id: "C2-U05"))
        let semicolonItem = try XCTUnwrap(semicolonUnit.unitTest?.items.first(where: { $0.id == "C2-U05-UNIT-TEST-10" }))
        XCTAssertTrue(GrammarGrader.grade(item: semicolonItem, textInput: "people do not serve laws ; laws serve people .").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: semicolonItem, textInput: "people do not serve laws laws serve people .").isCorrect)

        let topic = try XCTUnwrap(try repo.loadTopic(id: "A2-U04-T04"))
        let noCommaItem = try XCTUnwrap(topic.test?.items.first(where: { $0.id == "A2-U04-T04-TEST-04" }))
        XCTAssertTrue(GrammarGrader.grade(item: noCommaItem, textInput: "could you pass the salt please ?").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: noCommaItem, textInput: "could you pass , the salt please ?").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: noCommaItem, textInput: "could you the salt pass please ?").isCorrect)

        XCTAssertEqual(GrammarGrader.orderWordsDisplay("home , he called ."), "home, he called .")
        XCTAssertEqual(GrammarGrader.orderWordsDisplay("laws ; laws serve people ."), "laws; laws serve people .")
        let duplicate = GrammarItem(id: "duplicate", type: .orderWords, prompt: "", tokens: ["I", "I", "know"])
        XCTAssertFalse(GrammarExerciseAnswerInput.orderWordsComplete(item: duplicate, selectedIndices: [0, 2]))
        XCTAssertFalse(GrammarExerciseAnswerInput.orderWordsComplete(item: duplicate, selectedIndices: [0, 0, 2]))
        XCTAssertFalse(GrammarExerciseAnswerInput.orderWordsComplete(item: duplicate, selectedIndices: [0, 2, 3]))
        XCTAssertTrue(GrammarExerciseAnswerInput.orderWordsComplete(item: duplicate, selectedIndices: [0, 2, 1]))
        XCTAssertEqual(GrammarExerciseAnswerInput.orderWordsText(item: duplicate, selectedIndices: [0, 2, 1]), "I know I")
        XCTAssertNil(GrammarExerciseAnswerInput.orderWordsText(item: duplicate, selectedIndices: [0, 0, 2]))
        XCTAssertNil(GrammarExerciseAnswerInput.orderWordsText(item: duplicate, selectedIndices: [0, 2, 3]))

        let lexical = GrammarItem(id: "lexical", type: .orderWords, prompt: "",
            answers: ["I paid 1,000."], tokens: ["I", "paid", "1000", "."])
        XCTAssertFalse(GrammarGrader.grade(item: lexical, textInput: "I paid 1000.").isCorrect)
        XCTAssertEqual(GrammarGrader.orderWordsDisplay("I paid 1 ,000"), "I paid 1 ,000")
        XCTAssertEqual(GrammarGrader.orderWordsDisplay("A ;B"), "A ;B")
        let lexicalBoundary = GrammarItem(id: "boundary", type: .orderWords, prompt: "",
            answers: ["I paid 1,000."], tokens: ["I", "paid", "1", ",000"])
        XCTAssertFalse(GrammarGrader.grade(item: lexicalBoundary, textInput: "I paid 1 ,000").isCorrect)
        let emptyInventory = GrammarItem(id: "empty", type: .orderWords, prompt: "", answers: ["Go, please."])
        XCTAssertFalse(GrammarGrader.grade(item: emptyInventory, textInput: "Go please.").isCorrect)

        let transform = GrammarItem(id: "typed", type: .transform, prompt: "", answers: ["If you go, call me."])
        XCTAssertFalse(GrammarGrader.grade(item: transform, textInput: "If you go call me.").isCorrect)
        XCTAssertFalse(GrammarGrader.grade(item: transform, textInput: "If you go , call me.").isCorrect)
    }

    func testLoadsCourseIndexAndLazyUnit() throws {
        let courseURL = try PortableXCTestResources.app("grammar_course", ext: "json")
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
}
