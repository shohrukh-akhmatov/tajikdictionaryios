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

    func testTopicRequestUsesExactModeOwnerRepositoryVisitAndRetryRevision() {
        let expected = StudyClassicTopicRequest(revision: revision, visit: visit, origin: origin(mode: .tjRu),
            repositoryID: ObjectIdentifier(objects[3]))
        func matches(_ observed: WordGameLaunchOrigin?, revision candidate: UUID? = nil,
                     visit currentVisit: UUID? = nil, repository: Int = 3) -> Bool {
            expected.matches(revision: candidate ?? revision, visit: currentVisit ?? visit,
                origin: observed, repositoryID: ObjectIdentifier(objects[repository]))
        }
        XCTAssertEqual(expected.origin.mode, .tjRu)
        XCTAssertTrue(matches(origin(mode: .tjRu)))
        XCTAssertFalse(matches(origin()))
        XCTAssertFalse(matches(origin(mode: .tjRu), revision: UUID()))
        XCTAssertFalse(matches(origin(mode: .tjRu), visit: UUID()))
        XCTAssertFalse(matches(origin(mode: .tjRu), repository: 4))
        XCTAssertFalse(matches(origin(profile: "other", mode: .tjRu)))
        XCTAssertFalse(matches(origin(epoch: UUID(), mode: .tjRu)))
        XCTAssertFalse(matches(origin(sessionOverride: UUID(), mode: .tjRu)))
        XCTAssertFalse(matches(nil))
        XCTAssertFalse(expected.matches(revision: revision, visit: nil, origin: origin(mode: .tjRu),
                                       repositoryID: ObjectIdentifier(objects[3])))
    }

    func testTopicFailureAndSuccessfulEmptyNeverOfferStaleOrNonidenticalTopic() {
        let expected = StudyClassicTopicRequest(revision: revision, visit: visit, origin: origin(),
            repositoryID: ObjectIdentifier(objects[3]))
        let failure = StudyClassicTopicResult.failed(expected)
        let empty = StudyClassicTopicResult.loaded(expected, [])
        let loaded = StudyClassicTopicResult.loaded(expected, [.init(topic: "cafe\u{301}", count: 3)])
        XCTAssertNotEqual(failure, empty)
        XCTAssertFalse(failure.offers("cafe\u{301}"))
        XCTAssertFalse(empty.offers("cafe\u{301}"))
        XCTAssertTrue(loaded.offers("cafe\u{301}"))
        XCTAssertFalse(loaded.offers("café"))
        XCTAssertFalse(loaded.offers("another"))
        XCTAssertEqual(loaded.request, expected)

        XCTAssertEqual(StudyClassicTopicResult.validated(expected, rows: []), empty)
        XCTAssertEqual(StudyClassicTopicResult.validated(expected, rows: [.init(topic: "ok", count: 1)]),
                       .loaded(expected, [.init(topic: "ok", count: 1)]))
        XCTAssertEqual(StudyClassicTopicResult.validated(expected, rows: [.init(topic: " ", count: 1)]), failure)
        XCTAssertEqual(StudyClassicTopicResult.validated(expected, rows: [.init(topic: "ok", count: 0)]), failure)
        XCTAssertEqual(StudyClassicTopicResult.validated(expected, rows: [.init(topic: "cafe\u{301}", count: 1),
                                                                          .init(topic: "café", count: 2)]), failure)
    }


    func testLearnTopicSelectionSurvivesItsOwnPresentationButNotOwnerOrRepositoryChange() {
        let request = StudyClassicTopicRequest(revision: revision, visit: visit, origin: origin(mode: .uzEn),
            repositoryID: ObjectIdentifier(objects[3]))
        let proof = LearnTopicSelection(request: request, topic: "cafe\u{301}")
        func matches(_ source: GameDeckSource, observed: WordGameLaunchOrigin? = nil,
                     repository: Int = 3) -> Bool {
            proof.matches(source: source, origin: observed ?? origin(mode: .uzEn),
                          repositoryID: ObjectIdentifier(objects[repository]))
        }
        XCTAssertTrue(matches(.topic("cafe\u{301}")))
        XCTAssertFalse(matches(.topic("café")))
        XCTAssertFalse(matches(.topic("other")))
        XCTAssertFalse(matches(.smartMix))
        XCTAssertFalse(matches(.topic("cafe\u{301}"), observed: origin(mode: .tjEn)))
        XCTAssertFalse(matches(.topic("cafe\u{301}"), observed: origin(profile: "other", mode: .uzEn)))
        XCTAssertFalse(matches(.topic("cafe\u{301}"), observed: origin(epoch: UUID(), mode: .uzEn)))
        XCTAssertFalse(matches(.topic("cafe\u{301}"), observed: origin(sessionOverride: UUID(), mode: .uzEn)))
        XCTAssertFalse(matches(.topic("cafe\u{301}"), repository: 4))
        XCTAssertFalse(proof.matches(source: .topic("cafe\u{301}"), origin: nil,
                                     repositoryID: ObjectIdentifier(objects[3])))
    }


    func testFreshLearnTopicCannotAdoptAReplacementOptionsVisitOrRetry() {
        let selectedOrigin = origin(mode: .uzEn)
        let repository = ObjectIdentifier(objects[3])
        let request = StudyClassicTopicRequest(revision: revision, visit: visit, origin: selectedOrigin,
                                               repositoryID: repository)
        let selection = LearnTopicSelection(request: request, topic: "topic")
        let row = TopicCount(topic: "topic", count: 2)
        func admits(_ result: StudyClassicTopicResult?) -> Bool {
            selection.admitsFresh(source: .topic("topic"), result: result,
                                  origin: selectedOrigin, repositoryID: repository)
        }
        XCTAssertTrue(admits(.loaded(request, [row])))
        XCTAssertFalse(admits(nil))
        XCTAssertFalse(admits(.failed(request)))
        XCTAssertFalse(admits(.loaded(request, [])))
        let reopened = StudyClassicTopicRequest(revision: revision, visit: UUID(), origin: selectedOrigin,
                                                repositoryID: repository)
        let retried = StudyClassicTopicRequest(revision: UUID(), visit: visit, origin: selectedOrigin,
                                               repositoryID: repository)
        XCTAssertFalse(admits(.loaded(reopened, [row])))
        XCTAssertFalse(admits(.loaded(retried, [row])))
        // Only a previously admitted child/prompt uses the narrower frozen
        // proof, which does not mint a fresh parent visit.
        XCTAssertTrue(selection.matches(source: .topic("topic"), origin: selectedOrigin, repositoryID: repository))
    }

}
