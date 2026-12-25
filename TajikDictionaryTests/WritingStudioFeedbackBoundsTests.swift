import Foundation
import XCTest
@testable import TajikDictionary

final class WritingStudioFeedbackBoundsTests: XCTestCase {
    private let identity = NSObject()
    private let visit = UUID()
    private let revision = UUID()
    private let activation = UUID()
    private let session = UUID()
    private let access = UUID()

    private func check(_ draft: String, revision: UUID? = nil) -> WritingStudioCheck {
        let id = ObjectIdentifier(identity)
        return .init(owner: .init(settingsID: id, profileID: Array("fixture".utf8),
            profileCreatedAtMs: 1, role: "adult", activation: activation, session: session,
            mode: .tjEn, studyPlan: .free, writingAccessActivation: access,
            contextID: id, containerID: id), visit: visit, revision: revision ?? self.revision,
            draft: Array(draft.utf8), level: "B1", promptID: "fixture", dueWords: [], targetWords: [])
    }

    func testLimitIsUTF8BytesNotCharacterCount() {
        let ceiling = WritingStudioFeedbackAdmission.maximumDraftBytes
        XCTAssertEqual(ceiling, 4_000)
        XCTAssertTrue(WritingStudioFeedbackAdmission.fitsDraftLimit(String(repeating: "a", count: ceiling)))
        XCTAssertFalse(WritingStudioFeedbackAdmission.fitsDraftLimit(String(repeating: "a", count: ceiling + 1)))
        XCTAssertTrue(WritingStudioFeedbackAdmission.fitsDraftLimit(String(repeating: "é", count: ceiling / 2)))
        XCTAssertFalse(WritingStudioFeedbackAdmission.fitsDraftLimit(String(repeating: "é", count: ceiling / 2 + 1)))
        XCTAssertTrue(WritingStudioFeedbackAdmission.fitsDraftLimit(""))
    }

    func testOversizedInputCannotEnterOrConsumeAnAllowanceButCanBeShortened() {
        let long = check(String(repeating: "word ", count: 801))
        var consumptions = 0
        func canEvaluate(_ request: WritingStudioCheck, remaining: Int?) -> Bool {
            WritingStudioFeedbackAdmission.canEvaluate(request: request, current: request,
                completed: nil, remaining: remaining)
        }
        func accept(_ request: WritingStudioCheck, remaining: Int?) -> Bool {
            WritingStudioFeedbackAdmission.acceptResult(request: request, current: request,
                completed: nil, isCancelled: false, wordCount: 801, remaining: remaining,
                consume: { consumptions += 1; return true })
        }
        let allowances: [Int?] = [nil, 1]
        for remaining in allowances {
            XCTAssertFalse(canEvaluate(long, remaining: remaining))
            XCTAssertFalse(accept(long, remaining: remaining))
        }
        XCTAssertEqual(consumptions, 0)
        let shortened = check("A shorter complete sentence.", revision: UUID())
        XCTAssertTrue(canEvaluate(shortened, remaining: 1))
        XCTAssertFalse(WritingStudioFeedbackAdmission.acceptResult(request: long, current: shortened,
            completed: nil, isCancelled: false, wordCount: 801, remaining: 1,
            consume: { consumptions += 1; return true }))
        XCTAssertEqual(consumptions, 0)
        XCTAssertTrue(accept(shortened, remaining: 1))
        XCTAssertEqual(consumptions, 1)
        XCTAssertEqual(long.draft.count, 4_005) // original snapshot remains intact
    }
}
