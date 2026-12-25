import Foundation
import XCTest
@testable import TajikDictionary

final class SettingsBackupPickerGateTests: XCTestCase {
    private let settings = NSObject()
    private let context = NSObject()
    private let otherContext = NSObject()
    private let container = NSObject()
    private let activation = UUID()
    private let visit = UUID()
    private let localeRevision = UUID()

    private func scope(kind: ProfileKind = .adult, activation: UUID? = nil,
                       visit: UUID? = nil, localeRevision: UUID? = nil,
                       otherStore: Bool = false, anotherRegistryRow: Bool = false) -> SettingsBackupPickerScope {
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings), profileID: "fixture",
                                         createdAtMs: 1, kind: kind, activation: activation ?? self.activation,
                                         contextID: ObjectIdentifier(otherStore ? otherContext : context),
                                         containerID: ObjectIdentifier(container))
        var registry = [QualifiedStoreRegistryIdentity(id: "fixture", role: kind.rawValue, createdAtMs: 1)]
        if anotherRegistryRow {
            registry.append(.init(id: "other-fixture", role: ProfileKind.adult.rawValue, createdAtMs: 2))
        }
        return .init(mounted: .init(owner: owner, visit: visit ?? self.visit,
                                   localeRevision: localeRevision ?? self.localeRevision), registry: registry)
    }

    func testOnlyOriginalCurrentAdultForegroundMayReserveBeforePayload() {
        var gate = SettingsBackupPickerGate()
        let rendered = scope()
        XCTAssertNil(gate.begin(.export, rendered: nil, current: rendered, foreground: true))
        XCTAssertNil(gate.begin(.export, rendered: rendered, current: nil, foreground: true))
        XCTAssertNil(gate.begin(.export, rendered: rendered, current: rendered, foreground: false))
        let child = scope(kind: .child)
        XCTAssertNil(gate.begin(.inspect, rendered: child, current: child, foreground: true))
        for changed in [scope(activation: UUID()), scope(visit: UUID()), scope(localeRevision: UUID()),
                        scope(otherStore: true), scope(anotherRegistryRow: true)] {
            XCTAssertNil(gate.begin(.export, rendered: rendered, current: changed, foreground: true))
        }
        let operation = gate.begin(.export, rendered: rendered, current: rendered, foreground: true)!
        XCTAssertTrue(gate.permits(operation, current: rendered))
        XCTAssertNil(gate.begin(.inspect, rendered: rendered, current: rendered, foreground: true))
        XCTAssertFalse(gate.permits(operation, current: scope(otherStore: true)))
    }

    func testRetiredPickerMustDrainExactCallbackWithoutClearingSuccessor() {
        var gate = SettingsBackupPickerGate()
        let original = scope()
        let first = gate.begin(.export, rendered: original, current: original, foreground: true)!
        gate.retire()
        XCTAssertFalse(gate.permits(first, current: original))
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(.inspect, rendered: original, current: original, foreground: true))
        XCTAssertFalse(gate.drain(first, current: original))
        XCTAssertFalse(gate.isBusy)
        let second = gate.begin(.inspect, rendered: original, current: original, foreground: true)!
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertFalse(gate.drain(first, current: original))
        gate.cancel(first)
        XCTAssertEqual(second, gate.presented)
        XCTAssertTrue(gate.permits(second, current: original))
        gate.cancel(second)
        XCTAssertFalse(gate.isBusy)
    }

    func testInspectionRetainsExactOperationUntilReadResultAndRejectsStaleWork() {
        var gate = SettingsBackupPickerGate()
        let original = scope()
        let first = gate.begin(.inspect, rendered: original, current: original, foreground: true)!
        XCTAssertTrue(gate.drain(first, current: original))
        XCTAssertNil(gate.presented)
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(.export, rendered: original, current: original, foreground: true))
        gate.retire()
        let replacement = scope(activation: UUID(), visit: UUID())
        XCTAssertFalse(gate.permits(first, current: original))
        XCTAssertEqual(first, gate.processing)
        XCTAssertTrue(gate.isBusy)
        XCTAssertNil(gate.begin(.inspect, rendered: replacement, current: replacement, foreground: true))
        XCTAssertNil(gate.begin(.export, rendered: replacement, current: replacement, foreground: true))
        gate.cancel(first) // A delayed picker cancellation is not worker completion.
        XCTAssertEqual(first, gate.processing)
        XCTAssertTrue(gate.isBusy)
        // Actual completion releases only this orphan, without reporting it.
        XCTAssertFalse(gate.finishInspection(first, current: replacement))
        XCTAssertFalse(gate.isBusy)
        let next = gate.begin(.inspect, rendered: replacement, current: replacement, foreground: true)!
        XCTAssertFalse(gate.finishInspection(first, current: replacement))
        XCTAssertEqual(next, gate.presented)
        XCTAssertTrue(gate.drain(next, current: replacement))
        XCTAssertEqual(next, gate.processing)
        XCTAssertFalse(gate.finishInspection(first, current: replacement))
        XCTAssertEqual(next, gate.processing)
        XCTAssertTrue(gate.finishInspection(next, current: replacement))
        XCTAssertFalse(gate.finishInspection(next, current: replacement))
        XCTAssertFalse(gate.isBusy)
    }

    func testExportPreparationDoesNotPresentUntilExactValidCompletion() {
        var gate = SettingsBackupPickerGate()
        let original = scope()
        let first = gate.begin(.export, rendered: original, current: original, foreground: true)!
        XCTAssertTrue(gate.beginExportPreparation(first, current: original))
        XCTAssertNil(gate.presented)
        XCTAssertEqual(gate.processing, first)
        XCTAssertFalse(gate.drain(first, current: original))
        XCTAssertNil(gate.begin(.inspect, rendered: original, current: original, foreground: true))
        XCTAssertFalse(gate.finishExportPreparation(first, current: original, foreground: true, valid: false))
        XCTAssertFalse(gate.isBusy)
        let next = gate.begin(.export, rendered: original, current: original, foreground: true)!
        XCTAssertTrue(gate.beginExportPreparation(next, current: original))
        XCTAssertTrue(gate.finishExportPreparation(next, current: original, foreground: true, valid: true))
        XCTAssertEqual(gate.presented, next)
        XCTAssertNil(gate.processing)
        XCTAssertFalse(gate.finishExportPreparation(first, current: original, foreground: true, valid: true))
        XCTAssertTrue(gate.drain(next, current: original))
    }

    func testRetiredPreparationDrainsWithoutPresentingOrAdoptingAwayAndBack() {
        var gate = SettingsBackupPickerGate()
        let original = scope()
        let first = gate.begin(.export, rendered: original, current: original, foreground: true)!
        XCTAssertTrue(gate.beginExportPreparation(first, current: original))
        gate.retire()
        gate.cancel(first)
        XCTAssertTrue(gate.isBusy)
        XCTAssertFalse(gate.finishExportPreparation(first, current: original, foreground: true, valid: true))
        XCTAssertNil(gate.presented)
        XCTAssertFalse(gate.isBusy)
    }

    func testChangedOwnerAtPickerCompletionCannotInspectOrReportExport() {
        var gate = SettingsBackupPickerGate()
        let original = scope()
        let first = gate.begin(.inspect, rendered: original, current: original, foreground: true)!
        XCTAssertFalse(gate.drain(first, current: scope(activation: UUID())))
        XCTAssertFalse(gate.isBusy)
        let second = gate.begin(.export, rendered: original, current: original, foreground: true)!
        XCTAssertFalse(gate.drain(second, current: scope(visit: UUID())))
        XCTAssertFalse(gate.isBusy)
        let valid = gate.begin(.export, rendered: original, current: original, foreground: true)!
        XCTAssertTrue(gate.drain(valid, current: original))
        XCTAssertFalse(gate.drain(valid, current: original))
        XCTAssertFalse(gate.isBusy)
    }
}
