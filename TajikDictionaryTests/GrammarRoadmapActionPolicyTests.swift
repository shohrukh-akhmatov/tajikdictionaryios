import XCTest
@testable import TajikDictionary

final class GrammarRoadmapActionPolicyTests: XCTestCase {
    private let available = ["topic-A", "topic-B", "topic-C"]

    func testReviewOnlyOpensCurrentRenderedNonemptyDueList() {
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ["topic-A"], current: [], available: available))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: [], current: [], available: available))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ["topic-A"], current: ["topic-B"], available: available))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ["topic-A", "topic-B"], current: ["topic-B", "topic-A"], available: available))
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: ["topic-A"], current: ["topic-A"], available: available), "topic-A")
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: ["topic-A", "topic-B"], current: ["topic-A", "topic-B"], available: available), "interleaved")
    }

    func testUnknownOrDuplicateStoredRowsNeverCreateAnUnknownReviewTarget() {
        let absent = ["old-topic"]
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: absent, current: absent, available: available))
        let mixed = ["old-topic", "topic-B", "topic-C"]
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: mixed, current: mixed, available: available), "topic-B")
        let duplicate = ["topic-C", "topic-C", "topic-A"]
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: duplicate, current: duplicate, available: available), "topic-C")
        XCTAssertEqual(GrammarRoadmapActionPolicy.actionableIDs(duplicate, available: available), ["topic-C", "topic-A"])
    }

    func testWeakRecommendationsUseOnlyExactAvailableCurriculumIDsWithoutChangingInput() {
        let source = ["old-unit", "unit-B", "unit-A", "unit-B", "e\u{0301}"]
        let before = source
        XCTAssertEqual(GrammarRoadmapActionPolicy.actionableIDs(source,
            available: ["unit-A", "unit-B", "\u{00E9}"]), ["unit-B", "unit-A"])
        XCTAssertEqual(source, before)
        XCTAssertTrue(GrammarRoadmapActionPolicy.actionableIDs(["unknown"],
            available: ["unit-A"]).isEmpty)
    }
}
