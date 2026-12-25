import SwiftData
import XCTest
@testable import TajikDictionary

final class GrammarRoadmapActionPolicyTests: XCTestCase {
    private typealias Topic = GrammarRoadmapActionPolicy.TopicIdentity
    private func topic(_ id: String, unit: String = "unit", level: String = "A0") -> Topic {
        .init(topicID: id, unitID: unit, levelID: level)
    }
    private var available: [Topic] { [topic("A"), topic("B"), topic("C")] }

    private func snapshot(_ due: [Topic], all: [Topic]? = nil) -> GrammarRoadmapActionPolicy.ReviewSnapshot {
        GrammarRoadmapActionPolicy.reviewSnapshot(due: due, allRows: all ?? due, available: available)
    }

    func testReviewOnlyOpensCurrentRenderedNonemptyDueList() {
        let a = snapshot([topic("A")]), b = snapshot([topic("B")])
        let ab = snapshot([topic("A"), topic("B")]), ba = snapshot([topic("B"), topic("A")])
        let empty = snapshot([])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: empty))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: empty, current: empty))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: b))
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ab, current: ba))
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: a, current: a), "A")
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: ab, current: ab), "interleaved")
    }

    func testUnknownOrDuplicateStoredRowsNeverCreateAnUnavailableReviewTarget() {
        let absent = snapshot([topic("old-topic")])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: absent, current: absent))
        let mixed = snapshot([topic("old-topic"), topic("B"), topic("C")])
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: mixed, current: mixed), "B")
        let duplicate = snapshot([topic("C"), topic("C"), topic("A")])
        XCTAssertEqual(duplicate.actionable, ["A"])
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: duplicate, current: duplicate), "A")
        let ambiguousOnly = snapshot([topic("C"), topic("C")])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: ambiguousOnly, current: ambiguousOnly))
    }

    func testNonDueDuplicateAndWrongCourseIdentityAreExcluded() {
        let a = topic("A"), b = topic("B"), c = topic("C")
        let old = snapshot([a, b], all: [a, b])
        // A duplicate need not itself be due; a writer still cannot uniquely
        // identify A by its topic ID in the physical store.
        let changed = snapshot([a, b], all: [a, a, b])
        XCTAssertEqual(changed.actionable, ["B"])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: old, current: changed))
        XCTAssertEqual(GrammarRoadmapActionPolicy.reviewTarget(rendered: changed, current: changed), "B")
        let wrongUnit = topic("C", unit: "obsolete"), wrongLevel = topic("A", level: "B2")
        let wrong = snapshot([wrongUnit, wrongLevel, b])
        XCTAssertEqual(wrong.actionable, ["B"])
        XCTAssertNil(GrammarRoadmapActionPolicy.reviewTarget(rendered: snapshot([c]), current: snapshot([wrongUnit])))
    }

    func testCanonicalEquivalentStoredRowsAreAmbiguousNotSubstituted() {
        let composed = topic("\u{00E9}"), decomposed = topic("e\u{0301}")
        let proof = GrammarRoadmapActionPolicy.reviewSnapshot(due: [composed],
            allRows: [composed, decomposed], available: [composed])
        XCTAssertTrue(proof.actionable.isEmpty)
        let alias = GrammarRoadmapActionPolicy.reviewSnapshot(due: [decomposed],
            allRows: [decomposed], available: [composed])
        XCTAssertTrue(alias.actionable.isEmpty)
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

    @MainActor
    func testPersonalGrammarRowsMustBelongToTheMountedContextAndRemainLive() throws {
        let container = try ModelContainer(for: GrammarTopicProgressRecord.self, GrammarTestAttemptRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let mounted = ModelContext(container), foreign = ModelContext(container)
        mounted.autosaveEnabled = false
        foreign.autosaveEnabled = false
        let a = GrammarTopicProgressRecord(topicId: "a", unitId: "unit", levelId: "A0")
        let b = GrammarTopicProgressRecord(topicId: "b", unitId: "unit", levelId: "A0")
        let test = GrammarTestAttemptRecord(scope: "level", targetId: "A0", scorePct: 100,
            correctCount: 1, totalCount: 1, passed: true)
        mounted.insert(a)
        foreign.insert(b)
        foreign.insert(test)
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([a], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([a, b], context: mounted))
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([test], context: mounted))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([test], context: foreign))
        XCTAssertTrue(TodayQueryRowsAdmission.allCurrent([GrammarTopicProgressRecord](), context: mounted))
        try mounted.save()
        mounted.delete(a)
        XCTAssertFalse(TodayQueryRowsAdmission.allCurrent([a], context: mounted))
    }
}
