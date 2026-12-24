import Foundation
import XCTest
@testable import TajikDictionary

final class GlobalQuickLookupAdmissionTests: XCTestCase {
    private func owner(_ settings: NSObject, _ context: NSObject, _ container: NSObject,
                       activation: UUID = UUID()) -> WordGameMountedOwner {
        .init(settingsID: ObjectIdentifier(settings), profileID: "synthetic", createdAtMs: 1,
              kind: .adult, activation: activation, contextID: ObjectIdentifier(context),
              containerID: ObjectIdentifier(container))
    }

    func testOneVisitRequiresExactOwnerStoreRepositoryAndModeActivation() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repo = NSObject()
        let otherContext = NSObject(), otherRepo = NSObject(), otherContainer = NSObject()
        let mounted = owner(settings, context, container)
        let activation = UUID(), visit = UUID()
        let request = GlobalQuickLookupAdmission(visit: visit, query: "café", mode: .tjEn,
            modeActivation: activation, repositoryID: ObjectIdentifier(repo), owner: mounted)
        func admitted(_ current: WordGameMountedOwner?, mode: DictionaryMode = .tjEn,
                      modeActivation: UUID? = nil, repository: NSObject? = nil,
                      currentVisit: UUID? = nil, retired: Bool = false,
                      query: String = "café", foreground: Bool = true) -> Bool {
            request.matches(visit: retired ? nil : (currentVisit ?? visit), query: query, mode: mode,
                modeActivation: modeActivation ?? activation, repositoryID: ObjectIdentifier(repository ?? repo),
                owner: current, foreground: foreground)
        }
        XCTAssertTrue(admitted(mounted))
        XCTAssertFalse(admitted(nil))
        XCTAssertFalse(admitted(owner(settings, context, container))) // same ID, fresh activation
        XCTAssertFalse(admitted(owner(settings, otherContext, container, activation: mounted.activation)))
        XCTAssertFalse(admitted(owner(settings, context, otherContainer, activation: mounted.activation)))
        XCTAssertFalse(admitted(mounted, mode: .tjRu))
        XCTAssertFalse(admitted(mounted, modeActivation: UUID())) // returned to the same mode
        XCTAssertFalse(admitted(mounted, repository: otherRepo))
        XCTAssertFalse(admitted(mounted, retired: true))
        XCTAssertFalse(admitted(mounted, currentVisit: UUID()))
        XCTAssertFalse(admitted(mounted, query: "cafe\u{301}"))
        XCTAssertFalse(admitted(mounted, foreground: false))
    }

    func testSelectionDoesNotFollowReusedIDOrChangedSnapshot() {
        let selection = GlobalQuickLookupSelection(entryID: 7, language: .english,
            headword: "café", preview: "sample")
        func matches(_ id: Int64 = 7, language: Language = .english, headword: String = "café",
                     preview: String = "sample", mode: DictionaryMode = .tjEn) -> Bool {
            selection.matches(entryID: id, language: language, headword: headword,
                preview: preview, mode: mode)
        }
        XCTAssertTrue(matches())
        XCTAssertFalse(matches(8))
        XCTAssertFalse(matches(language: .tajik))
        XCTAssertFalse(matches(headword: "other"))
        XCTAssertFalse(matches(headword: "cafe\u{301}"))
        XCTAssertFalse(matches(preview: "another meaning"))
        XCTAssertFalse(matches(mode: .tjRu))
        let empty = GlobalQuickLookupSelection(entryID: 7, language: .english, headword: " ", preview: "")
        XCTAssertFalse(empty.matches(entryID: 7, language: .english, headword: " ", preview: "", mode: .tjEn))
        let invalid = GlobalQuickLookupSelection(entryID: 0, language: .english, headword: "word", preview: "")
        XCTAssertFalse(invalid.matches(entryID: 0, language: .english, headword: "word", preview: "", mode: .tjEn))
    }
    func testWarmRootReceiptCannotRebindToAnotherSceneRouteOrOwner() throws {
        let settings = NSObject(), context = NSObject(), container = NSObject(), repo = NSObject(), scene = NSObject()
        let mounted = self.owner(settings, context, container)
        let visit = UUID(), generation = UUID(), activation = UUID()
        let frame = GlobalQuickLookupRootFrame(rootVisit: visit, routeGeneration: generation,
            route: "dictionary", sceneID: ObjectIdentifier(scene), owner: mounted,
            repositoryID: ObjectIdentifier(repo), mode: .tjEn, modeActivation: activation)
        let otherScene = NSObject()
        let other = GlobalQuickLookupRootFrame(rootVisit: visit, routeGeneration: generation,
            route: "dictionary", sceneID: ObjectIdentifier(otherScene), owner: mounted,
            repositoryID: ObjectIdentifier(repo), mode: .tjEn, modeActivation: activation)
        let returnedRoute = GlobalQuickLookupRootFrame(rootVisit: visit, routeGeneration: UUID(),
            route: "dictionary", sceneID: ObjectIdentifier(scene), owner: mounted,
            repositoryID: ObjectIdentifier(repo), mode: .tjEn, modeActivation: activation)
        let changedOwner = self.owner(settings, context, container)
        let returnedOwner = GlobalQuickLookupRootFrame(rootVisit: visit, routeGeneration: generation,
            route: "dictionary", sceneID: ObjectIdentifier(scene), owner: changedOwner,
            repositoryID: ObjectIdentifier(repo), mode: .tjEn, modeActivation: activation)
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: "café", rendered: nil, observed: frame))
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: "café", rendered: frame, observed: nil))
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: "café", rendered: frame, observed: other))
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: "café", rendered: frame, observed: returnedRoute))
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: "café", rendered: frame, observed: returnedOwner))
        XCTAssertNil(GlobalQuickLookupLaunch.admit(query: " ", rendered: frame, observed: frame))
        let launch = try XCTUnwrap(GlobalQuickLookupLaunch.admit(query: "café", rendered: frame, observed: frame))
        XCTAssertTrue(launch.matches(launch, observed: frame))
        XCTAssertFalse(launch.matches(launch, observed: returnedRoute))
        XCTAssertFalse(launch.matches(launch, observed: returnedOwner))
        XCTAssertFalse(launch.matches(nil, observed: frame))
        let different = GlobalQuickLookupLaunch(id: launch.id, root: frame, query: "cafe\u{301}")
        XCTAssertFalse(launch.matches(different, observed: frame))
        XCTAssertTrue(launch.matchesMount(query: "café", mode: .tjEn, modeActivation: activation,
            repositoryID: ObjectIdentifier(repo), owner: mounted, parentCurrent: true))
        XCTAssertFalse(launch.matchesMount(query: "café", mode: .tjEn, modeActivation: activation,
            repositoryID: ObjectIdentifier(repo), owner: mounted, parentCurrent: false))
        XCTAssertFalse(launch.matchesMount(query: "café", mode: .tjEn, modeActivation: UUID(),
            repositoryID: ObjectIdentifier(repo), owner: mounted, parentCurrent: true))
        XCTAssertFalse(launch.matchesMount(query: "café", mode: .tjEn, modeActivation: activation,
            repositoryID: ObjectIdentifier(repo), owner: changedOwner, parentCurrent: true))
    }

}
