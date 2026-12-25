import Foundation
import XCTest
@testable import TajikDictionary

final class RootLinkCoverAdmissionTests: XCTestCase {
    func testExactWarmRootOnlyAdmitsCoverWithoutAlreadyPresentedModal() throws {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let repository = NSObject(), scene = NSObject(), otherScene = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let visit = UUID(), generation = UUID(), activation = UUID()
        func frame(rootVisit: UUID? = nil, routeGeneration: UUID? = nil,
                   sceneObject: NSObject? = nil) -> GlobalQuickLookupRootFrame {
            .init(rootVisit: rootVisit ?? visit, routeGeneration: routeGeneration ?? generation, route: "dictionary",
                  sceneID: ObjectIdentifier(sceneObject ?? scene), owner: owner,
                  repositoryID: ObjectIdentifier(repository), mode: .tjEn, modeActivation: activation)
        }
        let warm = frame()
        XCTAssertEqual(RootLinkCoverAdmission.admit(rendered: warm, observed: warm,
            routeEpochCurrent: true, competingPresentation: false), warm)
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: nil, observed: warm,
            routeEpochCurrent: true, competingPresentation: false))
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: warm, observed: nil,
            routeEpochCurrent: true, competingPresentation: false))
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: warm, observed: warm,
            routeEpochCurrent: false, competingPresentation: false))
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: warm, observed: warm,
            routeEpochCurrent: true, competingPresentation: true))
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: warm, observed: frame(routeGeneration: UUID()),
            routeEpochCurrent: true, competingPresentation: false))
        XCTAssertNil(RootLinkCoverAdmission.admit(rendered: warm, observed: frame(sceneObject: otherScene),
            routeEpochCurrent: true, competingPresentation: false))
    }

    func testRetirementCannotAdoptDifferentRootOwnerRepositoryOrBusyPresentation() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let repository = NSObject(), otherRepository = NSObject(), scene = NSObject(), otherScene = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .child, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let replacementOwner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "synthetic", createdAtMs: 1, kind: .child, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let visit = UUID(), activation = UUID()
        func frame(rootVisit: UUID? = nil, route: String = "dictionary",
                   ownerValue: WordGameMountedOwner? = nil, repo: NSObject? = nil,
                   sceneObject: NSObject? = nil, modeActivation: UUID? = nil) -> GlobalQuickLookupRootFrame {
            .init(rootVisit: rootVisit ?? visit, routeGeneration: UUID(), route: route,
                  sceneID: ObjectIdentifier(sceneObject ?? scene), owner: ownerValue ?? owner,
                  repositoryID: ObjectIdentifier(repo ?? repository), mode: .tjEn, modeActivation: modeActivation ?? activation)
        }
        let original = frame()
        XCTAssertNotNil(RootLinkCoverAdmission.admit(rendered: original, observed: original,
            routeEpochCurrent: true, competingPresentation: false))
        XCTAssertTrue(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: nil, competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(), competingPresentation: true))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(rootVisit: UUID()), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(route: "learn"), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(ownerValue: replacementOwner), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(repo: otherRepository), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(sceneObject: otherScene), competingPresentation: false))
        XCTAssertFalse(RootLinkCoverAdmission.remainsCurrent(original, observed: frame(modeActivation: UUID()), competingPresentation: false))
    }
}
