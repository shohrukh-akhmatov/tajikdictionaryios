import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class StudyUpgradeOwnershipTests: XCTestCase {
    private let settings = NSObject()
    private let context = NSObject()
    private let container = NSObject()
    private let activation = UUID()

    private func owner(kind: ProfileKind = .adult, profile: String = "adult",
                       createdAt: Int64 = 1, activationID: UUID? = nil,
                       contextID: ObjectIdentifier? = nil, containerID: ObjectIdentifier? = nil) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(settings), profileID: profile, createdAtMs: createdAt,
              kind: kind, activation: activationID ?? activation,
              contextID: contextID ?? ObjectIdentifier(context),
              containerID: containerID ?? ObjectIdentifier(container))
    }

    func testRenderedAdultButtonCannotOpenForChangedOwnerOrChild() throws {
        let original = owner()
        let visit = StudyUpgradeVisit()
        visit.begin(original)
        let token = try XCTUnwrap(visit.token)
        let otherContext = NSObject()
        let otherContainer = NSObject()
        for current in [owner(kind: .child), owner(profile: "other"), owner(createdAt: 2),
                        owner(activationID: UUID()), owner(contextID: ObjectIdentifier(otherContext)),
                        owner(containerID: ObjectIdentifier(otherContainer))] {
            XCTAssertNil(visit.open(renderedOwner: original, renderedToken: token, observedOwner: current))
        }
        XCTAssertNil(visit.open(renderedOwner: original, renderedToken: token, observedOwner: nil))
        XCTAssertNil(visit.open(renderedOwner: original, renderedToken: UUID(), observedOwner: original))
        let request = try XCTUnwrap(visit.open(renderedOwner: original, renderedToken: token, observedOwner: original))
        XCTAssertEqual(request.receipt.owner, original)
        XCTAssertTrue(visit.permits(request, observedOwner: original))
        XCTAssertNil(visit.open(renderedOwner: original, renderedToken: token, observedOwner: original))
    }

    func testDestinationCannotRemintAndChecksExactParentReceiptAndMount() throws {
        let original = owner()
        let visit = StudyUpgradeVisit()
        visit.begin(original)
        let token = try XCTUnwrap(visit.token)
        let request = try XCTUnwrap(visit.open(renderedOwner: original, renderedToken: token, observedOwner: original))
        var current: WordGameMountedOwner? = original
        let admission = StudyUpgradePaywallAdmission(request: request,
            parentCurrent: { visit.permits(request, observedOwner: current) })
        func permits(_ observed: WordGameMountedOwner?, mount: UUID?, active: String? = "adult",
                     mounted: String? = "adult", appActive: Bool = true, sceneActive: Bool = true) -> Bool {
            admission.permits(observedOwner: observed, mountID: mount,
                activeProfileID: active, mountedProfileID: mounted,
                applicationActive: appActive, sceneActive: sceneActive)
        }
        XCTAssertTrue(permits(original, mount: request.id))
        XCTAssertFalse(permits(original, mount: nil))
        XCTAssertFalse(permits(original, mount: UUID()))
        XCTAssertFalse(permits(owner(profile: "other"), mount: request.id))
        XCTAssertFalse(permits(original, mount: request.id, appActive: false))
        XCTAssertFalse(permits(original, mount: request.id, sceneActive: false))
        XCTAssertFalse(permits(original, mount: request.id, active: nil))
        XCTAssertFalse(permits(original, mount: request.id, mounted: nil))
        current = owner(activationID: UUID())
        XCTAssertFalse(permits(original, mount: request.id))
        current = original
        visit.close(request)
        XCTAssertFalse(permits(original, mount: request.id))
        XCTAssertNil(visit.open(renderedOwner: original, renderedToken: token, observedOwner: original))

        let nextToken = try XCTUnwrap(visit.token)
        let next = try XCTUnwrap(visit.open(renderedOwner: original, renderedToken: nextToken, observedOwner: original))
        XCTAssertNotEqual(next.id, request.id)
        XCTAssertFalse(request.matchesDismissal(next))
        XCTAssertTrue(next.matchesDismissal(next))
        visit.close(request) // Retained old dismissal must not close the new receipt.
        XCTAssertTrue(visit.permits(next, observedOwner: original))
        visit.endAppearance()
        XCTAssertFalse(visit.permits(next, observedOwner: original))
        visit.begin(original)
        XCTAssertNotEqual(visit.token, nextToken)
        XCTAssertNil(visit.open(renderedOwner: original, renderedToken: nextToken, observedOwner: original))
    }

    func testRawProfileBytesAndActualApplicationActivityAreRequired() throws {
        let nfc = owner(profile: "café")
        let nfd = owner(profile: "cafe\u{0301}")
        XCTAssertEqual(nfc.profileID, nfd.profileID) // Swift canonical String equality.
        XCTAssertFalse(StudyUpgradeOwnerBytes.matches(nfc, nfd))
        XCTAssertFalse(StudyUpgradeOwnerBytes.profileMatches(nfc, active: nfd.profileID, mounted: nfc.profileID))
        XCTAssertFalse(StudyUpgradeOwnerBytes.profileMatches(nfc, active: nfc.profileID, mounted: nfd.profileID))
        let visit = StudyUpgradeVisit()
        visit.begin(nfc)
        let token = try XCTUnwrap(visit.token)
        XCTAssertNil(visit.open(renderedOwner: nfc, renderedToken: token, observedOwner: nfd))
        let request = try XCTUnwrap(visit.open(renderedOwner: nfc, renderedToken: token, observedOwner: nfc))
        let admission = StudyUpgradePaywallAdmission(request: request, parentCurrent: { true })
        XCTAssertTrue(admission.permits(observedOwner: nfc, mountID: request.id,
            activeProfileID: nfc.profileID, mountedProfileID: nfc.profileID,
            applicationActive: true, sceneActive: true))
        XCTAssertFalse(admission.permits(observedOwner: nfd, mountID: request.id,
            activeProfileID: nfc.profileID, mountedProfileID: nfc.profileID,
            applicationActive: true, sceneActive: true))
        XCTAssertFalse(admission.permits(observedOwner: nfc, mountID: request.id,
            activeProfileID: nfc.profileID, mountedProfileID: nfd.profileID,
            applicationActive: true, sceneActive: true))
        XCTAssertFalse(admission.permits(observedOwner: nfc, mountID: request.id,
            activeProfileID: nfc.profileID, mountedProfileID: nfc.profileID,
            applicationActive: false, sceneActive: true))
        let forged = StudyUpgradePaywallRequest(receipt: .init(id: request.id, owner: nfd), visit: request.visit)
        XCTAssertFalse(forged.matchesDismissal(request))
        visit.close(forged)
        XCTAssertTrue(visit.permits(request, observedOwner: nfc))
    }

    func testChildUnknownAndRetiredOwnerNeverRemintOnNewAppearance() {
        let adult = owner()
        for first: WordGameMountedOwner? in [nil, owner(kind: .child)] {
            let visit = StudyUpgradeVisit()
            visit.begin(first)
            visit.endAppearance()
            visit.begin(adult)
            XCTAssertNil(visit.token)
            XCTAssertNil(visit.open(renderedOwner: adult, renderedToken: nil, observedOwner: adult))
        }
        let visit = StudyUpgradeVisit()
        visit.begin(adult)
        visit.retire()
        visit.begin(adult)
        XCTAssertNil(visit.token)
        XCTAssertNil(visit.open(renderedOwner: adult, renderedToken: nil, observedOwner: adult))
    }

    func testUnavailableAdultRouteUsesReopenNotParentMessageWithoutRegrant() {
        let adult = owner()
        for first: WordGameMountedOwner? in [nil, owner(kind: .child)] {
            let visit = StudyUpgradeVisit()
            visit.begin(first)
            if first == nil {
                XCTAssertEqual(visit.fallbackMessage(observedOwner: nil, visible: true, interactive: true), .reopen)
            } else {
                XCTAssertEqual(visit.fallbackMessage(observedOwner: first, visible: true, interactive: true), .askParent)
            }
            visit.begin(adult)
            XCTAssertEqual(visit.fallbackMessage(observedOwner: adult, visible: true, interactive: true), .reopen)
            XCTAssertNil(visit.open(renderedOwner: adult, renderedToken: nil, observedOwner: adult))
        }
        let visit = StudyUpgradeVisit()
        visit.begin(adult)
        visit.retire()
        XCTAssertEqual(visit.fallbackMessage(observedOwner: adult, visible: true, interactive: true), .reopen)
        XCTAssertNil(visit.token)
    }

    func testFallbackDoesNotDisruptAnAdmittedAdultOrInactivePresentation() throws {
        let adult = owner()
        let visit = StudyUpgradeVisit()
        visit.begin(adult)
        let token = try XCTUnwrap(visit.token)
        XCTAssertEqual(visit.fallbackMessage(observedOwner: adult, visible: true, interactive: true), .none)
        XCTAssertEqual(visit.fallbackMessage(observedOwner: owner(profile: "other"), visible: true, interactive: true), .reopen)
        XCTAssertEqual(visit.fallbackMessage(observedOwner: nil, visible: false, interactive: true), .none)
        XCTAssertEqual(visit.fallbackMessage(observedOwner: nil, visible: true, interactive: false), .none)
        let receipt = try XCTUnwrap(visit.open(renderedOwner: adult, renderedToken: token, observedOwner: adult))
        XCTAssertEqual(visit.fallbackMessage(observedOwner: adult, visible: true, interactive: true), .none)
        XCTAssertTrue(visit.permits(receipt, observedOwner: adult))
    }
}
