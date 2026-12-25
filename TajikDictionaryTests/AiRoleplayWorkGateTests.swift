import Foundation
import XCTest
@testable import TajikDictionary

final class AiRoleplayWorkGateTests: XCTestCase {
    private let objects = (0..<4).map { _ in NSObject() }
    private let activation = UUID(), modeActivation = UUID(), session = UUID()
    private let routeVisit = UUID(), visit = UUID(), revision = UUID(), entitlement = UUID()

    private func access(profile: String = "learner", created: Int64 = 1,
                        route: UUID? = nil, epoch: UUID? = nil,
                        modeEpoch: UUID? = nil, practice: UUID? = nil,
                        plan: StudyPlan = .plus, paidEpoch: UUID? = nil,
                        otherContext: Bool = false) -> AiRoleplayAccess {
        let owner = EntryDetailActionReceipt(
            settingsID: ObjectIdentifier(objects[0]), profileIDBytes: Data(profile.utf8),
            profileCreatedAtMs: created, role: .adult, activation: epoch ?? activation,
            contextID: ObjectIdentifier(objects[otherContext ? 3 : 1]),
            containerID: ObjectIdentifier(objects[2]), dictionaryMode: .tjEn,
            dictionaryModeActivation: modeEpoch ?? modeActivation, studyMode: .tjEn,
            practiceSessionID: practice ?? session, routeEntryID: 7, routeVisitID: route ?? routeVisit
        )
        return .init(owner: owner, plan: plan, entitlementActivation: paidEpoch ?? entitlement)
    }

    private func snapshot(access: AiRoleplayAccess? = nil, visit: UUID? = nil,
                          scenario: String = "cafe", turn: Int = 1,
                          revision: UUID? = nil, draft: String = "I would like tea.") -> AiRoleplaySnapshot {
        .init(access: access ?? self.access(), visit: visit ?? self.visit,
              scenario: scenario, completedTurn: turn,
              draftRevision: revision ?? self.revision, draftBytes: Array(draft.utf8))
    }

    func testEveryChangedOwnerPlanVisitTurnScenarioOrDraftRejectsOldReply() throws {
        let original = snapshot()
        let changed: [AiRoleplaySnapshot?] = [
            nil, snapshot(visit: UUID()), snapshot(scenario: "airport"), snapshot(turn: 2),
            snapshot(revision: UUID()), snapshot(draft: "A newer reply."),
            snapshot(access: access(profile: "other")), snapshot(access: access(created: 2)),
            snapshot(access: access(route: UUID())), snapshot(access: access(epoch: UUID())),
            snapshot(access: access(modeEpoch: UUID())), snapshot(access: access(practice: UUID())),
            snapshot(access: access(plan: .free)), snapshot(access: access(paidEpoch: UUID())),
            snapshot(access: access(otherContext: true))
        ]
        for current in changed {
            var gate = AiRoleplayWorkGate()
            let old = try XCTUnwrap(gate.begin(original))
            XCTAssertEqual(gate.finish(old, current: current, cancelled: false), .rejected)
            XCTAssertNil(gate.active)
            XCTAssertNil(gate.draining)
        }
        // Canonically equivalent Unicode is not byte-exact input.
        var bytes = AiRoleplayWorkGate()
        let accented = try XCTUnwrap(bytes.begin(snapshot(draft: "\u{e9}")))
        XCTAssertEqual(bytes.finish(accented, current: snapshot(draft: "e\u{301}"), cancelled: false), .rejected)
    }

    func testRetiredNativeWorkDrainsBeforeSuccessorAndCannotClearNewerRequest() throws {
        let original = snapshot()
        let edited = snapshot(revision: UUID(), draft: "I would like coffee.")
        var gate = AiRoleplayWorkGate()
        let stale = try XCTUnwrap(gate.begin(original))
        gate.retire()
        XCTAssertNil(gate.active)
        XCTAssertEqual(gate.draining, stale.id)
        XCTAssertNil(gate.begin(edited))
        XCTAssertEqual(gate.finish(AiRoleplayRequest(snapshot: edited), current: edited, cancelled: false), .wrongDrain)
        XCTAssertEqual(gate.draining, stale.id)
        XCTAssertEqual(gate.finish(stale, current: edited, cancelled: true), .retired)
        let newer = try XCTUnwrap(gate.begin(edited))
        XCTAssertEqual(gate.finish(stale, current: edited, cancelled: false), .wrongDrain)
        XCTAssertEqual(gate.active, newer)
        XCTAssertEqual(gate.draining, newer.id)
        XCTAssertEqual(gate.finish(newer, current: edited, cancelled: false), .accepted)
        XCTAssertEqual(gate.finish(newer, current: edited, cancelled: false), .wrongDrain)
    }

    func testOnlyExactUncancelledCurrentRequestMayAdvanceTurnAndClearDraft() throws {
        let current = snapshot()
        var gate = AiRoleplayWorkGate()
        let first = try XCTUnwrap(gate.begin(current))
        XCTAssertNil(gate.begin(current))
        XCTAssertEqual(gate.finish(first, current: current, cancelled: true), .rejected)
        let second = try XCTUnwrap(gate.begin(current))
        XCTAssertTrue(second.permits(current: current, active: second, cancelled: false))
        XCTAssertFalse(second.permits(current: current, active: first, cancelled: false))
        XCTAssertEqual(gate.finish(second, current: current, cancelled: false), .accepted)
        XCTAssertNil(gate.active)
        XCTAssertNil(gate.draining)
    }
    func testOversizedInputKeepsDraftOutsideWorkerAndCannotBegin() throws {
        XCTAssertTrue(AiExplainInputBudget.permits(String(repeating: "é", count: 2000)))
        let oversized = String(repeating: "é", count: 2001)
        XCTAssertFalse(AiExplainInputBudget.permits(oversized))
        XCTAssertNil(AiExplainInputBudget.admittedBytes(oversized))
        XCTAssertFalse(AiExplainInputBudget.exactAdmittedMatch(oversized, oversized))
        XCTAssertTrue(AiExplainInputBudget.exactAdmittedMatch("word", "word"))
        let original = snapshot()
        let blocked = AiRoleplaySnapshot(access: original.access, visit: original.visit,
            scenario: original.scenario, completedTurn: original.completedTurn,
            draftRevision: UUID(), draftBytes: [], draftTooLarge: true)
        var gate = AiRoleplayWorkGate()
        XCTAssertNil(gate.begin(blocked))
        XCTAssertNil(gate.draining)
        let shortened = snapshot(revision: UUID(), draft: "short reply")
        let work = try XCTUnwrap(gate.begin(shortened))
        XCTAssertEqual(gate.finish(work, current: blocked, cancelled: false), .rejected)
        XCTAssertNil(gate.draining)
    }

}
