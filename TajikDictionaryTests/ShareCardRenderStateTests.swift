import Foundation
import XCTest
@testable import TajikDictionary

final class ShareCardRenderStateTests: XCTestCase {
    private let objects = (0..<3).map { _ in NSObject() }
    private let ownerEpoch = UUID(), session = UUID(), visit = UUID(), revision = UUID()
    private let content = ShareCardContent(symbol: "star", headline: "Fixture", subtitle: nil, stats: [])

    private func owner(epoch: UUID? = nil) -> WordGameLaunchOrigin {
        .init(owner: .init(settingsID: ObjectIdentifier(objects[0]), profileID: "learner",
                          createdAtMs: 1, kind: .adult, activation: epoch ?? ownerEpoch,
                          contextID: ObjectIdentifier(objects[1]), containerID: ObjectIdentifier(objects[2])),
              practiceSessionID: session, mode: .tjEn)
    }

    private func receipt(owner: WordGameLaunchOrigin? = nil, visit: UUID? = nil, revision: UUID? = nil,
                         content: ShareCardContent? = nil) -> ShareCardRenderReceipt {
        .init(owner: owner ?? self.owner(), visit: visit ?? self.visit,
              revision: revision ?? self.revision, content: content ?? self.content)
    }

    func testFailedRenderRequiresExplicitFreshRetryAndNeverBecomesReadyFromLateResult() {
        var state = ShareCardRenderState()
        let old = receipt()
        XCTAssertTrue(state.begin(old, current: old))
        XCTAssertEqual(state.status(for: old), .loading)
        XCTAssertTrue(state.finish(old, current: old, rendered: false, cancelled: false))
        XCTAssertEqual(state.status(for: old), .failed)
        XCTAssertFalse(state.begin(old, current: old))
        XCTAssertFalse(state.finish(old, current: old, rendered: true, cancelled: false))

        let retry = receipt(revision: UUID())
        state.retire()
        XCTAssertTrue(state.begin(retry, current: retry))
        XCTAssertFalse(state.finish(old, current: retry, rendered: true, cancelled: false))
        XCTAssertEqual(state.status(for: retry), .loading)
        XCTAssertTrue(state.finish(retry, current: retry, rendered: true, cancelled: false))
        XCTAssertEqual(state.status(for: retry), .ready)
    }

    func testDifferentOwnerVisitPayloadAndFormatNeverAdoptOldBitmap() {
        let original = receipt()
        let changed: [ShareCardRenderReceipt?] = [
            nil, receipt(owner: owner(epoch: UUID())), receipt(visit: UUID()),
            receipt(revision: UUID()), receipt(content: content.withFormat(.story)),
            receipt(content: content.withTheme(.pamirMidnight))
        ]
        for expected in changed {
            var state = ShareCardRenderState()
            XCTAssertTrue(state.begin(original, current: original))
            XCTAssertFalse(state.finish(original, current: expected, rendered: true, cancelled: false))
            if let expected {
                XCTAssertEqual(state.status(for: expected), .idle)
            }
            state.retire()
            XCTAssertEqual(state.status(for: original), .idle)
            XCTAssertFalse(state.finish(original, current: original, rendered: true, cancelled: false))
        }
    }

    func testCanceledOrUndecodableImageCannotRemainReady() {
        let original = receipt()
        var state = ShareCardRenderState()
        XCTAssertTrue(state.begin(original, current: original))
        XCTAssertTrue(state.finish(original, current: original, rendered: true, cancelled: true))
        XCTAssertEqual(state.status(for: original), .failed)
        let fresh = receipt(revision: UUID())
        state.retire()
        XCTAssertTrue(state.begin(fresh, current: fresh))
        XCTAssertTrue(state.finish(fresh, current: fresh, rendered: true, cancelled: false))
        XCTAssertFalse(state.failReady(original, current: fresh))
        XCTAssertEqual(state.status(for: fresh), .ready)
        XCTAssertTrue(state.failReady(fresh, current: fresh))
        XCTAssertEqual(state.status(for: fresh), .failed)
        XCTAssertFalse(state.begin(fresh, current: fresh))
    }
}
