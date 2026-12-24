import Foundation
import XCTest
@testable import TajikDictionary

final class ReaderQuickLookupAdmissionTests: XCTestCase {
    func testScopedReadRequiresExactParentMountQueryDirectionAndRepository() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repository = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "synthetic",
            createdAtMs: 1, kind: .adult, activation: UUID(), contextID: ObjectIdentifier(context),
            containerID: ObjectIdentifier(container))
        let reused = WordGameMountedOwner(settingsID: owner.settingsID, profileID: owner.profileID,
            createdAtMs: owner.createdAtMs, kind: owner.kind, activation: UUID(), contextID: owner.contextID,
            containerID: owner.containerID)
        let repo = ObjectIdentifier(repository)
        let request = ReaderQuickLookupAdmission(id: UUID(), query: "café", mode: .tjEn, repositoryID: repo, owner: owner)
        XCTAssertTrue(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: false))
        XCTAssertFalse(request.matches(query: "cafe\u{301}", mode: .tjEn, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjRu, repositoryID: repo, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: nil, owner: owner, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: nil, parentCurrent: true))
        XCTAssertFalse(request.matches(query: "café", mode: .tjEn, repositoryID: repo, owner: reused, parentCurrent: true))
        let fresh = ReaderQuickLookupAdmission(id: UUID(), query: request.query, mode: request.mode, repositoryID: repo, owner: owner)
        XCTAssertNotEqual(request, fresh)
    }
}
