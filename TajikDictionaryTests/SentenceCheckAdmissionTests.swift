import Foundation
import XCTest
@testable import TajikDictionary

final class SentenceCheckAdmissionTests: XCTestCase {
    private let identity = NSObject()
    private let otherContext = NSObject()
    private let activation = UUID()
    private let session = UUID()
    private let planActivation = UUID()
    private let visit = UUID()
    private let revision = UUID()

    private func owner(profile: String = "learner", created: Int64 = 1,
                       activation: UUID? = nil, session: UUID? = nil,
                       plan: StudyPlan = .free, access: UUID? = nil,
                       differentContext: Bool = false) -> WritingStudioOwner {
        WritingStudioOwner(settingsID: ObjectIdentifier(identity), profileID: Array(profile.utf8),
                           profileCreatedAtMs: created, role: "adult", activation: activation ?? self.activation,
                           session: session ?? self.session, mode: .tjEn, studyPlan: plan,
                           writingAccessActivation: access ?? planActivation,
                           contextID: ObjectIdentifier(differentContext ? otherContext : identity),
                           containerID: ObjectIdentifier(identity))
    }

    private func request(owner: WritingStudioOwner? = nil, visit: UUID? = nil,
                         revision: UUID? = nil, draft: String = "Did it work? Yes!") -> SentenceCheckRequest {
        .init(owner: owner ?? self.owner(), visit: visit ?? self.visit,
              revision: revision ?? self.revision, draft: Array(draft.utf8))
    }

    func testExistingSentenceBoundariesPreserveQuestionExclamationEllipsisAndDecimals() {
        XCTAssertEqual(SentenceCheck.sentences(in: "Mr. Lee paid 3.14. Did you? Yes! Wait..."),
                       ["Mr. Lee paid 3.14.", "Did you?", "Yes!", "Wait..."])
        XCTAssertEqual(SentenceCheck.sentences(in: "Really?!\nNo…\r\nMaybe"), ["Really?!", "No…", "Maybe"])
        XCTAssertEqual(SentenceCheck.sentences(in: "Dr. Smith waits. Ms. Jones asks?"),
                       ["Dr. Smith waits.", "Ms. Jones asks?"])
        XCTAssertEqual(SentenceCheck.sentences(in: "unfinished thought"), ["unfinished thought"])
        XCTAssertEqual(SentenceCheck.sentences(in: " 123! \n ... "), [])
    }

    func testCanceledOrRetiredFeedbackNeverSpendsAllowanceEvenAfterAwayAndBack() {
        let old = request()
        let candidates: [SentenceCheckRequest?] = [
            nil, request(visit: UUID()), request(revision: UUID()),
            request(draft: "Different question?"), request(owner: owner(profile: "other")),
            request(owner: owner(created: 2)), request(owner: owner(activation: UUID())),
            request(owner: owner(session: UUID())), request(owner: owner(plan: .plus)),
            request(owner: owner(access: UUID())), request(owner: owner(differentContext: true)),
        ]
        var spent = 0
        for current in candidates {
            XCTAssertFalse(SentenceCheckAdmission.accept(request: old, current: current,
                completed: nil, isCancelled: false, count: 2, resultsCount: 2, remaining: 3,
                consume: { spent += 2; return true }))
        }
        XCTAssertFalse(SentenceCheckAdmission.accept(request: old, current: old,
            completed: nil, isCancelled: true, count: 2, resultsCount: 2, remaining: 3,
            consume: { spent += 2; return true }))
        XCTAssertEqual(spent, 0)
    }

    func testOnlyCompleteCurrentFeedbackUsesFinalQuotaOnceAndRejectsReplay() {
        let value = request()
        var spends = 0
        let consume = { spends += 1; return true }
        XCTAssertTrue(SentenceCheckAdmission.permits(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, remaining: 3))
        XCTAssertFalse(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, resultsCount: 1, remaining: 3, consume: consume))
        XCTAssertFalse(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, resultsCount: 2, remaining: 1, consume: consume))
        XCTAssertFalse(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 0, resultsCount: 0, remaining: 3, consume: consume))
        XCTAssertEqual(spends, 0)
        XCTAssertTrue(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, resultsCount: 2, remaining: 2, consume: consume))
        XCTAssertFalse(SentenceCheckAdmission.accept(request: value, current: value,
            completed: value, isCancelled: false, count: 2, resultsCount: 2, remaining: 3, consume: consume))
        XCTAssertEqual(spends, 1)
        XCTAssertFalse(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, resultsCount: 2, remaining: 2, consume: { false }))
        XCTAssertTrue(SentenceCheckAdmission.accept(request: value, current: value,
            completed: nil, isCancelled: false, count: 2, resultsCount: 2, remaining: nil, consume: { true }))
    }

    func testRetiredSentenceCheckHoldsPhysicalSlotWithoutSpending() throws {
        var slot = WritingStudioAnalysisSlot()
        let old = request()
        let first = try XCTUnwrap(slot.begin())
        let edited = request(revision: UUID(), draft: "Another question?")
        // Edit, suspend or owner retirement logically cancels first; none
        // releases the physical slot or starts another native check.
        for _ in 0..<5 {
            XCTAssertNil(slot.begin())
            XCTAssertEqual(slot.ticket, first)
        }
        var spends = 0
        let consume = { spends += 1; return true }
        XCTAssertFalse(SentenceCheckAdmission.accept(request: old, current: edited,
            completed: nil, isCancelled: true, count: 2, resultsCount: 2, remaining: 3, consume: consume))
        XCTAssertEqual(spends, 0)
        XCTAssertTrue(slot.finish(first))
        let second = try XCTUnwrap(slot.begin())
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(slot.finish(first))
        XCTAssertEqual(slot.ticket, second)
        XCTAssertTrue(slot.finish(second))
        XCTAssertTrue(SentenceCheckAdmission.accept(request: edited, current: edited,
            completed: nil, isCancelled: false, count: 1, resultsCount: 1, remaining: 3, consume: consume))
        XCTAssertEqual(spends, 1)
    }
}
