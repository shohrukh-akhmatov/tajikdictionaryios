import Foundation
import UIKit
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

    func testFailedRenderRequiresExplicitFreshRetryAndNeverBecomesReadyFromLateResult() throws {
        var state = ShareCardRenderState()
        let old = receipt()
        let oldID = try XCTUnwrap(state.begin(old, current: old))
        XCTAssertEqual(state.status(for: old), .loading)
        XCTAssertTrue(state.finish(old, current: old, id: oldID, rendered: false, cancelled: false))
        XCTAssertEqual(state.status(for: old), .failed)
        XCTAssertNil(state.begin(old, current: old))
        XCTAssertFalse(state.finish(old, current: old, id: oldID, rendered: true, cancelled: false))

        let retry = receipt(revision: UUID())
        state.retire()
        let retryID = try XCTUnwrap(state.begin(retry, current: retry))
        XCTAssertFalse(state.finish(old, current: retry, id: oldID, rendered: true, cancelled: false))
        XCTAssertEqual(state.status(for: retry), .loading)
        XCTAssertTrue(state.finish(retry, current: retry, id: retryID, rendered: true, cancelled: false))
        XCTAssertEqual(state.status(for: retry), .ready)
        XCTAssertTrue(state.admitsImage(retryID, for: retry, current: retry))
        XCTAssertFalse(state.admitsImage(oldID, for: retry, current: retry))
    }

    func testDifferentOwnerVisitPayloadAndFormatNeverAdoptOldBitmap() throws {
        let original = receipt()
        let changed: [ShareCardRenderReceipt?] = [
            nil, receipt(owner: owner(epoch: UUID())), receipt(visit: UUID()),
            receipt(revision: UUID()), receipt(content: content.withFormat(.story)),
            receipt(content: content.withTheme(.pamirMidnight))
        ]
        for expected in changed {
            var state = ShareCardRenderState()
            let id = try XCTUnwrap(state.begin(original, current: original))
            XCTAssertFalse(state.finish(original, current: expected, id: id, rendered: true, cancelled: false))
            XCTAssertFalse(state.admitsImage(id, for: original, current: expected))
            if let expected {
                XCTAssertEqual(state.status(for: expected), .idle)
            }
            state.retire()
            XCTAssertEqual(state.status(for: original), .idle)
            XCTAssertFalse(state.finish(original, current: original, id: id, rendered: true, cancelled: false))
        }
    }

    func testCanceledRenderCannotRemainReadyAndSameReceiptGetsFreshID() throws {
        let original = receipt()
        var state = ShareCardRenderState()
        let oldID = try XCTUnwrap(state.begin(original, current: original))
        XCTAssertTrue(state.finish(original, current: original, id: oldID, rendered: true, cancelled: true))
        XCTAssertEqual(state.status(for: original), .failed)
        XCTAssertFalse(state.admitsImage(oldID, for: original, current: original))
        state.retire()
        let freshID = try XCTUnwrap(state.begin(original, current: original))
        XCTAssertNotEqual(oldID, freshID)
        XCTAssertFalse(state.finish(original, current: original, id: oldID, rendered: true, cancelled: false))
        XCTAssertTrue(state.isRendering(freshID, for: original, current: original))
        XCTAssertTrue(state.finish(original, current: original, id: freshID, rendered: true, cancelled: false))
        XCTAssertTrue(state.admitsImage(freshID, for: original, current: original))
        XCTAssertFalse(state.admitsImage(oldID, for: original, current: original))
        XCTAssertNil(state.begin(original, current: original))
    }

    @MainActor
    func testRenderedImageWrapperRetainsExactUIKitBitmap() {
        let source = UIImage()
        let id = UUID()
        let rendered = ShareCardRenderedImage(id: id, image: source)
        XCTAssertEqual(rendered.id, id)
        XCTAssertTrue(rendered.image === source)
    }
}
