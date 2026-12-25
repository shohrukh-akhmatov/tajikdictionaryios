import Foundation
import XCTest
@testable import TajikDictionary

final class StudyClassicLaunchReceiptTests: XCTestCase {
    private let objects = (0..<5).map { _ in NSObject() }
    private let activation = UUID(), session = UUID(), visit = UUID(), revision = UUID()

    private func origin(profile: String = "learner", context: Int = 1, epoch: UUID? = nil,
                        sessionOverride: UUID? = nil, mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(objects[0]), profileID: profile,
            createdAtMs: 1, kind: .adult, activation: epoch ?? activation,
            contextID: ObjectIdentifier(objects[context]), containerID: ObjectIdentifier(objects[2]))
        return .init(owner: owner, practiceSessionID: sessionOverride ?? session, mode: mode)
    }

    private func receipt(source: GameDeckSource = .topic("cafe\u{301}")) -> StudyClassicLaunchReceipt {
        .init(origin: origin(), repositoryID: ObjectIdentifier(objects[3]), parentVisit: visit,
              sourceRevision: revision, source: source)
    }

    func testTapRequiresExactRenderedScopeAndRejectsAwayAndBackSourceRevision() {
        let expected = receipt()
        func tap(_ origin: WordGameLaunchOrigin?, visit observedVisit: UUID? = nil,
                 revision observedRevision: UUID? = nil, source: GameDeckSource = .topic("cafe\u{301}"),
                 repository: Int = 3, foreground: Bool = true, options: Bool = true,
                 competitor: Bool = false) -> Bool {
            expected.admitsTap(parentVisit: observedVisit ?? visit, sourceRevision: observedRevision ?? revision,
                source: source, origin: origin, repositoryID: ObjectIdentifier(objects[repository]),
                foreground: foreground, optionsVisible: options, otherPresentation: competitor)
        }
        XCTAssertEqual(expected.initialTopic?.utf8.map { $0 }, "cafe\u{301}".utf8.map { $0 })
        XCTAssertTrue(tap(origin()))
        XCTAssertFalse(tap(nil))
        XCTAssertFalse(tap(origin(profile: "other")))
        XCTAssertFalse(tap(origin(context: 4)))
        XCTAssertFalse(tap(origin(epoch: UUID())))
        XCTAssertFalse(tap(origin(sessionOverride: UUID())))
        XCTAssertFalse(tap(origin(mode: .tjRu)))
        XCTAssertFalse(tap(origin(), visit: UUID()))
        XCTAssertFalse(tap(origin(), revision: UUID()))
        XCTAssertFalse(tap(origin(), source: .topic("café")))
        XCTAssertFalse(tap(origin(), source: .smartMix))
        XCTAssertFalse(tap(origin(), repository: 4))
        XCTAssertFalse(tap(origin(), foreground: false))
        XCTAssertFalse(tap(origin(), options: false))
        XCTAssertFalse(tap(origin(), competitor: true))
        XCTAssertNil(receipt(source: .smartMix).initialTopic)
    }

    func testInitialMountConsumesOnlyPendingRouteNotParentVisibility() {
        let expected = receipt()
        func mount(_ pending: StudyClassicLaunchReceipt?, mountedID: UUID? = nil,
                   current: WordGameLaunchOrigin? = nil, revision observedRevision: UUID? = nil,
                   source: GameDeckSource = .topic("cafe\u{301}"), repository: Int = 3,
                   foreground: Bool = true, options: Bool = true, competitor: Bool = false) -> Bool {
            expected.admitsInitialMount(pending: pending, mountedID: mountedID,
                sourceRevision: observedRevision ?? revision, source: source, origin: current ?? origin(),
                repositoryID: ObjectIdentifier(objects[repository]), foreground: foreground,
                optionsVisible: options, otherPresentation: competitor)
        }
        // Navigation push retires the parent visit. A still-pending, exact
        // route may mount once without requiring the parent to remain visible.
        XCTAssertTrue(mount(expected))
        XCTAssertFalse(mount(nil))
        XCTAssertFalse(mount(receipt()))
        XCTAssertFalse(mount(expected, mountedID: expected.id))
        XCTAssertFalse(mount(expected, current: origin(sessionOverride: UUID())))
        XCTAssertFalse(mount(expected, current: origin(profile: "other")))
        XCTAssertFalse(mount(expected, revision: UUID()))
        XCTAssertFalse(mount(expected, source: .topic("café")))
        XCTAssertFalse(mount(expected, repository: 4))
        XCTAssertFalse(mount(expected, foreground: false))
        XCTAssertFalse(mount(expected, options: false))
        XCTAssertFalse(mount(expected, competitor: true))
    }

    func testCanonicalEquivalentProfileStringsDoNotAuthorizeInitialMount() {
        let expected = StudyClassicLaunchReceipt(origin: origin(profile: "cafe\u{301}"),
            repositoryID: ObjectIdentifier(objects[3]), parentVisit: visit, sourceRevision: revision, source: .smartMix)
        XCTAssertTrue(expected.matchesMount(origin: origin(profile: "cafe\u{301}"),
            repositoryID: ObjectIdentifier(objects[3])))
        XCTAssertFalse(expected.matchesMount(origin: origin(profile: "café"),
            repositoryID: ObjectIdentifier(objects[3])))
    }
}
