import Foundation
import XCTest
@testable import TajikDictionary

final class GradedReaderParentLaunchTests: XCTestCase {
    private func owner(identity: NSObject, context: NSObject, activation: UUID,
                       mode: DictionaryMode = .tjEn) -> WordGameLaunchOrigin {
        .init(owner: .init(settingsID: ObjectIdentifier(identity), profileID: "fixture",
                           createdAtMs: 1, kind: .adult, activation: activation,
                           contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(context)),
              practiceSessionID: activation, mode: mode)
    }

    func testOriginalParentVisitIssuesExactReceiptAndRejectsReplacement() {
        let settings = NSObject(), context = NSObject(), repository = NSObject(), otherRepository = NSObject()
        let mounted = owner(identity: settings, context: context, activation: UUID())
        let original = GradedReaderParentScope(owner: mounted, visit: UUID(), repositoryID: ObjectIdentifier(repository))
        let id = UUID()
        let receipt = original.receipt(current: original, id: id)
        XCTAssertEqual(receipt?.id, id)
        XCTAssertEqual(receipt?.owner, mounted)
        XCTAssertEqual(receipt?.readerVisit, original.visit)
        XCTAssertTrue(receipt?.admits(owner: mounted, repositoryID: original.repositoryID) == true)
        XCTAssertNil(original.receipt(current: nil))
        XCTAssertNil(original.receipt(current: .init(owner: mounted, visit: UUID(), repositoryID: original.repositoryID)))
        XCTAssertNil(original.receipt(current: .init(owner: mounted, visit: original.visit, repositoryID: ObjectIdentifier(otherRepository))))
    }

    func testUnknownOrReplacedOwnerAndUnavailableRepositoryNeverMintReceipt() {
        let settings = NSObject(), context = NSObject(), repo = NSObject()
        let initial = owner(identity: settings, context: context, activation: UUID())
        let replaced = owner(identity: settings, context: context, activation: UUID())
        let visit = UUID(), repoID = ObjectIdentifier(repo)
        let original = GradedReaderParentScope(owner: initial, visit: visit, repositoryID: repoID)
        XCTAssertNil(original.receipt(current: .init(owner: replaced, visit: visit, repositoryID: repoID)))
        let ownerless = GradedReaderParentScope(owner: nil, visit: visit, repositoryID: repoID)
        XCTAssertNil(ownerless.receipt(current: ownerless))
        let noRepo = GradedReaderParentScope(owner: initial, visit: visit, repositoryID: nil)
        XCTAssertNil(noRepo.receipt(current: noRepo))
        XCTAssertNil(original.receipt(current: ownerless))
        XCTAssertNil(original.receipt(current: noRepo))
    }
    func testLocalGuestGetsOnlySeparatelyTypedPublicReceipt() throws {
        let settings = NSObject(), context = NSObject(), repo = NSObject(), otherRepo = NSObject()
        let local = owner(identity: settings, context: context, activation: UUID())
        let other = owner(identity: settings, context: context, activation: UUID())
        let visit = UUID(), repoID = ObjectIdentifier(repo), id = UUID()
        let scope = GradedReaderParentScope(owner: nil, mountedLocalOwner: local, visit: visit, repositoryID: repoID)
        let publicReceipt = try XCTUnwrap(scope.publicReceipt(current: scope, id: id))
        XCTAssertNil(scope.receipt(current: scope))
        XCTAssertEqual(publicReceipt.id, id)
        XCTAssertEqual(publicReceipt.readerVisit, visit)
        XCTAssertTrue(publicReceipt.admits(owner: local, repositoryID: repoID))
        XCTAssertFalse(publicReceipt.admits(owner: other, repositoryID: repoID))
        XCTAssertFalse(publicReceipt.admits(owner: nil, repositoryID: repoID))
        XCTAssertFalse(publicReceipt.admits(owner: local, repositoryID: ObjectIdentifier(otherRepo)))
        XCTAssertNil(scope.publicReceipt(current: .init(owner: nil, mountedLocalOwner: other,
                                                       visit: visit, repositoryID: repoID), id: id))
        XCTAssertNil(scope.publicReceipt(current: .init(owner: nil, mountedLocalOwner: local,
                                                       visit: UUID(), repositoryID: repoID), id: id))
        let unknown = GradedReaderParentScope(owner: nil, visit: visit, repositoryID: repoID)
        XCTAssertNil(unknown.publicReceipt(current: unknown, id: id))
        let noRepo = GradedReaderParentScope(owner: nil, mountedLocalOwner: local, visit: visit, repositoryID: nil)
        XCTAssertNil(noRepo.publicReceipt(current: noRepo, id: id))
        let registered = GradedReaderParentScope(owner: local, visit: visit, repositoryID: repoID)
        XCTAssertNil(registered.publicReceipt(current: registered, id: id))
        XCTAssertNotNil(registered.receipt(current: registered, id: id))
    }

    func testPublicFirstMountRequiresOriginalParentAndNoCompetitor() throws {
        let settings = NSObject(), context = NSObject(), repo = NSObject()
        let local = owner(identity: settings, context: context, activation: UUID())
        let visit = UUID(), parentVisit = UUID(), repoID = ObjectIdentifier(repo), id = UUID()
        let scope = GradedReaderParentScope(owner: nil, mountedLocalOwner: local, visit: visit, repositoryID: repoID)
        let receipt = try XCTUnwrap(scope.publicReceipt(current: scope, id: id, parentVisit: parentVisit))
        XCTAssertEqual(receipt.readerVisit, visit)
        XCTAssertEqual(receipt.parentVisit, parentVisit)
        func admits(pending: GradedReaderPublicLaunchReceipt? = nil, usePending: Bool = true,
                    parent: UUID? = nil, useParent: Bool = true, presentation: UUID? = nil,
                    mounted: UUID? = nil, foreground: Bool = true, ownCover: Bool = true,
                    competing: Bool = false) -> Bool {
            receipt.admitsInitialMount(pending: usePending ? receipt : pending,
                presentationID: presentation ?? id, mountedID: mounted,
                parentVisit: useParent ? parentVisit : parent, owner: local, repositoryID: repoID,
                foreground: foreground, ownCoverPresented: ownCover, otherPresentation: competing)
        }
        XCTAssertTrue(admits())
        XCTAssertFalse(admits(usePending: false))
        XCTAssertFalse(admits(useParent: false))
        XCTAssertFalse(admits(parent: UUID(), useParent: false))
        XCTAssertFalse(admits(presentation: UUID()))
        XCTAssertFalse(admits(mounted: id))
        XCTAssertFalse(admits(foreground: false))
        XCTAssertFalse(admits(ownCover: false))
        XCTAssertFalse(admits(competing: true))
    }
}
