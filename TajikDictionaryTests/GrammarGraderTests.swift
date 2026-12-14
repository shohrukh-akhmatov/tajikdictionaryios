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
}
