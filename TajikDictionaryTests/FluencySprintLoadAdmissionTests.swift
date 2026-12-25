import Foundation
import XCTest
@testable import TajikDictionary

final class FluencySprintLoadAdmissionTests: XCTestCase {
    private func owner(_ id: String = "learner", activation: UUID, objects: [NSObject]) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(objects[0]), profileID: id, createdAtMs: 42,
            kind: .adult, activation: activation, contextID: ObjectIdentifier(objects[1]),
            containerID: ObjectIdentifier(objects[2]))
    }

    private func scope(owner: WordGameMountedOwner, session: UUID, visit: UUID = UUID(),
                       generation: UUID = UUID(), repository: NSObject? = nil,
                       mode: DictionaryMode = .tjEn) -> FluencySprintLoadScope {
        .init(generation: generation, identity: .init(visit: visit,
            origin: .init(owner: owner, practiceSessionID: session, mode: mode),
            repositoryID: repository.map { ObjectIdentifier($0) }))
    }

    func testMissingRepositoryDoesNotStartOrConsumeTheReadSlot() throws {
        let objects = (0..<4).map { _ in NSObject() }
        let original = owner(activation: UUID(), objects: objects), session = UUID(), visit = UUID()
        var gate = FluencySprintLoadAdmission()
        let unavailable = scope(owner: original, session: session, visit: visit)
        XCTAssertNil(gate.begin(scope: unavailable))
        XCTAssertNil(gate.active)
        let available = scope(owner: original, session: session, visit: visit, repository: objects[3])
        let read = try XCTUnwrap(gate.begin(scope: available))
        XCTAssertTrue(gate.admits(read, current: available))
        XCTAssertEqual(gate.finish(read, current: available), .current)
        XCTAssertNil(gate.active)
    }

    func testStalePhysicalReadCannotPublishOrReleaseTheSuccessorSlot() throws {
        let objects = (0..<5).map { _ in NSObject() }
        let original = owner(activation: UUID(), objects: objects), session = UUID(), visit = UUID()
        let a = scope(owner: original, session: session, visit: visit, repository: objects[3])
        let newVisit = scope(owner: original, session: session, repository: objects[3])
        let newMode = scope(owner: original, session: session, visit: visit, repository: objects[3], mode: .tjRu)
        let newRepository = scope(owner: original, session: session, visit: visit, repository: objects[4])
        var gate = FluencySprintLoadAdmission()
        let first = try XCTUnwrap(gate.begin(scope: a))
        XCTAssertFalse(gate.admits(first, current: nil))
        XCTAssertFalse(gate.admits(first, current: newVisit))
        XCTAssertFalse(gate.admits(first, current: newMode))
        XCTAssertFalse(gate.admits(first, current: newRepository))
        XCTAssertNil(gate.begin(scope: newVisit))
        XCTAssertEqual(gate.active, first)
        XCTAssertEqual(gate.finish(first, current: newVisit), .retired)
        let next = try XCTUnwrap(gate.begin(scope: newVisit))
        XCTAssertEqual(gate.finish(first, current: newVisit), .ignored)
        XCTAssertEqual(gate.active, next)
        XCTAssertTrue(gate.admits(next, current: newVisit))
        XCTAssertEqual(gate.finish(next, current: newVisit), .current)
        XCTAssertNil(gate.active)
    }

    func testForegroundVisitAndOriginalPhysicalOwnerNeverRebindOnABA() throws {
        let objects = (0..<3).map { _ in NSObject() }, activation = UUID()
        let original = owner("é", activation: activation, objects: objects)
        let alias = owner("e\u{0301}", activation: activation, objects: objects)
        XCTAssertTrue(FluencySprintLoadAdmission.samePhysicalOwner(original, original))
        XCTAssertFalse(FluencySprintLoadAdmission.samePhysicalOwner(original, alias))
        XCTAssertFalse(FluencySprintLoadAdmission.samePhysicalOwner(original,
            owner("é", activation: UUID(), objects: objects)))
        let a = try XCTUnwrap(FluencySprintLoadAdmission.foregroundVisit(nil,
            visible: true, active: true, originalOwnerCurrent: true, retired: false))
        XCTAssertEqual(FluencySprintLoadAdmission.foregroundVisit(a,
            visible: true, active: true, originalOwnerCurrent: true, retired: false), a)
        let retired = FluencySprintLoadAdmission.foregroundVisit(a,
            visible: true, active: false, originalOwnerCurrent: true, retired: false)
        XCTAssertNil(retired)
        let b = try XCTUnwrap(FluencySprintLoadAdmission.foregroundVisit(retired,
            visible: true, active: true, originalOwnerCurrent: true, retired: false))
        XCTAssertNotEqual(a, b)
        XCTAssertNil(FluencySprintLoadAdmission.foregroundVisit(b,
            visible: true, active: true, originalOwnerCurrent: false, retired: false))
        XCTAssertNil(FluencySprintLoadAdmission.foregroundVisit(nil,
            visible: true, active: true, originalOwnerCurrent: true, retired: true))
    }
}
