import Foundation
import XCTest
@testable import TajikDictionary

@MainActor
final class RootAdsMountTests: XCTestCase {
    private func owner(_ settings: NSObject, _ context: NSObject, _ container: NSObject,
                       profileID: String = "adult", createdAtMs: Int64 = 1,
                       kind: ProfileKind = .adult, activation: UUID) -> WordGameMountedOwner {
        WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: profileID,
                             createdAtMs: createdAtMs, kind: kind, activation: activation,
                             contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
    }

    func testForegroundLossDoesNotReplaceMountedOwnerAndStaleIdentityIsDenied() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let activation = UUID()
        let current = owner(settings, context, container, activation: activation)
        let gate = RootAdsMount()
        gate.owner = current
        XCTAssertFalse(gate.owns(current, observed: current))
        gate.visible = true
        gate.presentationReady = true
        XCTAssertTrue(gate.owns(current, observed: current))
        XCTAssertTrue(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1))
        XCTAssertFalse(gate.permitsPresentation(liveReady: false, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1)) // modal changed before root observation
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 2,
            foregroundScene: true, keyWindowCount: 1)) // a background second root must not borrow active window
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: false, keyWindowCount: 1))
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 0))
        gate.presentationReady = false
        XCTAssertFalse(gate.permitsPresentation(liveReady: true, connectedSceneCount: 1,
            foregroundScene: true, keyWindowCount: 1))
        XCTAssertTrue(gate.owns(current, observed: current)) // SDK modal loss of focus is not identity
        XCTAssertFalse(gate.owns(current, observed: nil))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, context, container, activation: UUID())))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, context, container, createdAtMs: 2, activation: activation)))
        XCTAssertFalse(gate.owns(current, observed: owner(settings, NSObject(), container, activation: activation)))
        let child = owner(settings, context, container, kind: .child, activation: activation)
        gate.owner = child
        XCTAssertFalse(gate.owns(child, observed: child))
        gate.release()
        XCTAssertNil(gate.owner)
        XCTAssertFalse(gate.presentationReady)
    }
}
