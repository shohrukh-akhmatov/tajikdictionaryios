import Foundation
import XCTest
@testable import TajikDictionary

final class GrammarRoadmapIndexPolicyTests: XCTestCase {
    private func fixture(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("roadmap-fixture-\(UUID()).json")
        try Data(text.utf8).write(to: url)
        return url
    }

    func testActualRepositoryMissingMalformedAndUnusableAreTerminal() throws {
        XCTAssertThrowsError(try GrammarRepository(courseURL: nil).loadIndex()) {
            XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead($0))
        }
        for raw in ["{", "[]"] {
            let url = try fixture(raw)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertThrowsError(try GrammarRepository(courseURL: url).loadIndex()) {
                XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead($0))
            }
        }
        for raw in [
            "{}",
            #"{"levels":[{"id":"A1"}],"units":[{"id":"u","level":"A1","topics":[]}]}"#,
            #"{"levels":[{"id":"A1"}],"units":[{"id":"u","level":"A2","topics":[{"id":"t"}]}]}"#,
            #"{"levels":[{"id":"A1"}],"units":[{"id":"u","level":"A1","topics":[{"id":"t"},{"id":"t"}]}]}"#,
        ] {
            let url = try fixture(raw)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertFalse(GrammarRoadmapIndexPolicy.isUsable(try GrammarRepository(courseURL: url).loadIndex()))
        }
        let valid = try fixture(#"{"levels":[{"id":"A1"}],"units":[{"id":"u","level":"A1","topics":[{"id":"t","unit":"u","level":"A1"}]}]}"#)
        defer { try? FileManager.default.removeItem(at: valid) }
        let course = try GrammarRepository(courseURL: valid).loadIndex()
        XCTAssertTrue(GrammarRoadmapIndexPolicy.isUsable(course))
        XCTAssertEqual(course.unit(id: "u")?.level, "A1")
    }

    func testOnlyExplicitTransientReadCauseMayRetry() {
        for code in [POSIXErrorCode.EINTR, .EAGAIN, .EBUSY] {
            let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue), userInfo: nil)
            XCTAssertTrue(GrammarRoadmapIndexPolicy.isRetryableRead(cause))
            let wrapped = NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileReadUnknown.rawValue,
                                  userInfo: [NSUnderlyingErrorKey: cause])
            XCTAssertTrue(GrammarRoadmapIndexPolicy.isRetryableRead(wrapped))
        }
        for code in [POSIXErrorCode.ENOENT, .EACCES, .EIO] {
            XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead(
                NSError(domain: NSPOSIXErrorDomain, code: Int(code.rawValue), userInfo: nil)))
        }
        XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead(
            NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileReadUnknown.rawValue, userInfo: nil)))
        XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead(
            NSError(domain: "GrammarRepository", code: 404, userInfo: nil)))
        XCTAssertFalse(GrammarRoadmapIndexPolicy.isRetryableRead(CancellationError()))
    }

    func testOldRequestAttemptDeepLinkModeAndOwnerNeverCommit() {
        let profile = UUID(), mode = UUID(), retry = UUID(), attempt = UUID()
        func request(unit: String? = "u", pair: DictionaryMode = .tjEn,
                     profileID: UUID? = nil, modeID: UUID? = nil, retryID: UUID? = nil) -> GrammarRoadmapIndexRequest {
            .init(initialUnitId: unit, mode: pair, profileActivation: profileID ?? profile,
                  modeActivation: modeID ?? mode, retryID: retryID ?? retry)
        }
        let expected = request()
        XCTAssertTrue(expected.admits(current: expected, attempt: attempt, currentAttempt: attempt, cancelled: false))
        XCTAssertFalse(expected.admits(current: expected, attempt: attempt, currentAttempt: attempt, cancelled: true))
        XCTAssertFalse(expected.admits(current: expected, attempt: attempt, currentAttempt: UUID(), cancelled: false))
        for current in [request(unit: nil), request(unit: "v"), request(pair: .tjRu),
                        request(profileID: UUID()), request(modeID: UUID()), request(retryID: UUID())] {
            XCTAssertFalse(expected.admits(current: current, attempt: attempt, currentAttempt: attempt, cancelled: false))
        }
    }
}
