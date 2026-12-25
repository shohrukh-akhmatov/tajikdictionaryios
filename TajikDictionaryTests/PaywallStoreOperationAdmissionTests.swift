import Foundation
import XCTest
@testable import TajikDictionary

final class PaywallStoreOperationAdmissionTests: XCTestCase {
    private let retained = (0..<5).map { _ in NSObject() }
    private let mount = UUID(), activation = UUID(), epoch = UUID()

    private func receipt(mountID: UUID? = nil, profile: String = "learner",
                         activation: UUID? = nil, kind: ProfileKind = .adult) -> PaywallAdultReceipt {
        .init(id: mountID ?? mount, owner: .init(
            settingsID: ObjectIdentifier(retained[0]), profileID: profile,
            createdAtMs: 1, kind: kind, activation: activation ?? self.activation,
            contextID: ObjectIdentifier(retained[1]), containerID: ObjectIdentifier(retained[2])
        ))
    }

    func testNewStoreOperationRequiresExactAdultReceiptActiveSceneAndApplication() {
        let expected = receipt(), scene = ObjectIdentifier(retained[3])
        func allowed(current: PaywallAdultReceipt?, activeScene: Bool = true, activeApp: Bool = true,
                     observed: ObjectIdentifier? = nil, liveEpoch: UUID? = nil) -> Bool {
            PaywallStoreOperationAdmission.permits(expected: expected, current: current,
                expectedScene: scene, observedScene: observed ?? scene,
                renderedEpoch: epoch, liveEpoch: liveEpoch ?? epoch,
                sceneActive: activeScene, applicationActive: activeApp)
        }
        XCTAssertTrue(allowed(current: expected))
        XCTAssertFalse(allowed(current: nil))
        XCTAssertFalse(allowed(current: receipt(mountID: UUID())))
        XCTAssertFalse(allowed(current: receipt(profile: "other")))
        XCTAssertFalse(allowed(current: receipt(activation: UUID())))
        XCTAssertFalse(allowed(current: expected, activeScene: false))
        XCTAssertFalse(allowed(current: expected, activeApp: false))
        XCTAssertFalse(allowed(current: expected, observed: ObjectIdentifier(retained[4])))
        // Foreground ABA cannot authorize the previous rendered tap, even
        // after the same owner and scene become active again.
        XCTAssertFalse(allowed(current: expected, liveEpoch: UUID()))
        XCTAssertFalse(PaywallStoreOperationAdmission.permits(expected: expected, current: expected,
            expectedScene: nil, observedScene: scene, renderedEpoch: epoch, liveEpoch: epoch,
            sceneActive: true, applicationActive: true))
        XCTAssertFalse(PaywallStoreOperationAdmission.permits(expected: expected, current: expected,
            expectedScene: scene, observedScene: nil, renderedEpoch: epoch, liveEpoch: epoch,
            sceneActive: true, applicationActive: true))
        let child = receipt(kind: .child)
        XCTAssertFalse(PaywallStoreOperationAdmission.permits(expected: child, current: child,
            expectedScene: scene, observedScene: scene, renderedEpoch: epoch, liveEpoch: epoch,
            sceneActive: true, applicationActive: true))
    }

    func testFreshForegroundTapMayProceedWithoutRemintingMountedAdultReceipt() {
        let expected = receipt(), scene = ObjectIdentifier(retained[3]), newEpoch = UUID()
        // This is only a pre-submission guard. System UI can temporarily
        // deactivate the scene; the original adult receipt stays intact.
        XCTAssertTrue(expected.matches(observedOwner: expected.owner, activeReceipt: expected))
        XCTAssertFalse(PaywallStoreOperationAdmission.permits(expected: expected, current: expected,
            expectedScene: scene, observedScene: scene, renderedEpoch: epoch, liveEpoch: newEpoch,
            sceneActive: false, applicationActive: true))
        XCTAssertTrue(PaywallStoreOperationAdmission.permits(expected: expected, current: expected,
            expectedScene: scene, observedScene: scene, renderedEpoch: newEpoch, liveEpoch: newEpoch,
            sceneActive: true, applicationActive: true))
    }
}
