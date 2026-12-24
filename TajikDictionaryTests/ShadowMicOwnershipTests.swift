import Foundation
import XCTest
@testable import TajikDictionary

final class ShadowMicOwnershipTests: XCTestCase {
    private let savedRoutes = UUID()

    private func scope(clip: Int = 0, visit: UUID = UUID(), profile: UUID = UUID(),
                       savedRoutesReceipt: UUID? = nil) -> ShadowMicScope {
        ShadowMicScope(visit: visit, profileReceipt: profile,
                       savedRoutesReceipt: savedRoutesReceipt ?? savedRoutes, clip: clip)
    }

    func testOnePendingPermissionAndCurrentDenialAreConsumed() throws {
        let current = scope()
        var owner = ShadowMicOwnership()
        let request = try XCTUnwrap(owner.beginPermission(expectedScope: current, currentScope: current))
        XCTAssertNil(owner.beginPermission(expectedScope: current, currentScope: current))
        XCTAssertEqual(owner.resolvePermission(request, currentScope: current, granted: false), .denied)
        XCTAssertEqual(owner.resolvePermission(request, currentScope: current, granted: true), .ignored)
        XCTAssertNil(owner.activeTake)
        XCTAssertNotNil(owner.beginPermission(expectedScope: current, currentScope: current))
    }

    func testSameClipLeaveAndReturnCannotStartOldRequestOrConsumeNewRequest() throws {
        let profile = UUID()
        let previous = scope(profile: profile)
        let returned = scope(profile: profile)
        var owner = ShadowMicOwnership()
        let old = try XCTUnwrap(owner.beginPermission(expectedScope: previous, currentScope: previous))
        owner.invalidate()
        let new = try XCTUnwrap(owner.beginPermission(expectedScope: returned, currentScope: returned))
        XCTAssertEqual(owner.resolvePermission(old, currentScope: returned, granted: true), .ignored)
        guard case .record(let take) = owner.resolvePermission(new, currentScope: returned, granted: true) else {
            return XCTFail("New explicit tap should own the recorder")
        }
        XCTAssertEqual(owner.activeTake, take)
    }

    func testStaleRecordTapCannotMintPermissionAfterClipRoundTrip() throws {
        let profile = UUID()
        let before = scope(clip: 0, profile: profile)
        let differentClip = scope(clip: 1, profile: profile)
        let returned = scope(clip: 0, profile: profile)
        var owner = ShadowMicOwnership()

        // No permission was pending; these are retained Record actions, not callbacks.
        XCTAssertNil(owner.beginPermission(expectedScope: before, currentScope: differentClip))
        XCTAssertNil(owner.beginPermission(expectedScope: before, currentScope: returned))
        XCTAssertNil(owner.beginPermission(expectedScope: before, currentScope: nil))
        let fresh = try XCTUnwrap(owner.beginPermission(expectedScope: returned, currentScope: returned))
        XCTAssertEqual(fresh.scope, returned)
    }

    func testClipAndProfileChangesDenyOldPermissionWithoutRecomposition() throws {
        let visit = UUID()
        let profile = UUID()
        let original = scope(clip: 2, visit: visit, profile: profile)
        for replacement in [scope(clip: 3, visit: visit, profile: profile), scope(clip: 2, visit: visit)] {
            var owner = ShadowMicOwnership()
            let old = try XCTUnwrap(owner.beginPermission(expectedScope: original, currentScope: original))
            XCTAssertEqual(owner.resolvePermission(old, currentScope: replacement, granted: true), .ignored)
            XCTAssertNil(owner.activeTake)
        }
    }

    func testSameIDRestoreFencesRetainedTapAndGrantBeforeRecomposition() throws {
        let visit = UUID()
        let profile = UUID()
        let original = scope(clip: 2, visit: visit, profile: profile)
        let restored = scope(clip: 2, visit: visit, profile: profile, savedRoutesReceipt: UUID())
        XCTAssertNotEqual(original, restored)
        var owner = ShadowMicOwnership()
        XCTAssertNil(owner.beginPermission(expectedScope: original, currentScope: restored))
        let old = try XCTUnwrap(owner.beginPermission(expectedScope: original, currentScope: original))
        XCTAssertEqual(owner.resolvePermission(old, currentScope: restored, granted: true), .ignored)
        XCTAssertNil(owner.activeTake)
        let fresh = try XCTUnwrap(owner.beginPermission(expectedScope: restored, currentScope: restored))
        XCTAssertEqual(owner.resolvePermission(old, currentScope: restored, granted: true), .ignored)
        guard case .record(let take) = owner.resolvePermission(fresh, currentScope: restored, granted: true) else {
            return XCTFail("A new tap after restoration should own its recording")
        }
        XCTAssertEqual(owner.retainedScope, restored)
        XCTAssertNotEqual(owner.retainedScope, original)
        XCTAssertEqual(owner.finishTake(take.id), take)
    }

    func testOldTimeoutOrStopCannotStopReplacementRecorder() throws {
        let current = scope()
        var owner = ShadowMicOwnership()
        func grant(in owner: inout ShadowMicOwnership) throws -> ShadowMicTake {
            let request = try XCTUnwrap(owner.beginPermission(expectedScope: current, currentScope: current))
            guard case .record(let take) = owner.resolvePermission(request, currentScope: current, granted: true) else {
                throw FakeRecorderError.noLease
            }
            return take
        }
        let first = try grant(in: &owner)
        var fakeStopped: [UUID] = []
        if let stopped = owner.finishTake(first.id) { fakeStopped.append(stopped.id) }
        let replacement = try grant(in: &owner)
        if let stopped = owner.finishTake(first.id) { fakeStopped.append(stopped.id) }
        XCTAssertEqual(fakeStopped, [first.id])
        XCTAssertEqual(owner.activeTake, replacement)
        if let stopped = owner.finishTake(replacement.id) { fakeStopped.append(stopped.id) }
        XCTAssertEqual(fakeStopped, [first.id, replacement.id])
    }

    func testDismissalInvalidatesPermissionAndRecorderGeneration() throws {
        let current = scope()
        var owner = ShadowMicOwnership()
        let pending = try XCTUnwrap(owner.beginPermission(expectedScope: current, currentScope: current))
        owner.invalidate()
        XCTAssertEqual(owner.resolvePermission(pending, currentScope: nil, granted: true), .ignored)
        let next = try XCTUnwrap(owner.beginPermission(expectedScope: current, currentScope: current))
        guard case .record(let take) = owner.resolvePermission(next, currentScope: current, granted: true) else {
            return XCTFail("Expected a fake recording lease")
        }
        owner.invalidate()
        XCTAssertNil(owner.finishTake(take.id))
        XCTAssertNil(owner.retainedScope)
    }

    private enum FakeRecorderError: Error { case noLease }
}

final class ShadowHardwareStartGateTests: XCTestCase {
    func testRevokedPreparedRequestCannotStartHardware() {
        let gate = ShadowHardwareStartGate()
        let id = UUID()
        gate.arm(id)
        XCTAssertTrue(gate.permits(id))
        gate.revoke(id)
        var starts = 0
        XCTAssertNil(gate.startOnce(id) { starts += 1; return true })
        XCTAssertEqual(starts, 0)
    }

    func testOneStartPerGenerationAndStaleRetirementCannotRevokeSuccessor() {
        let gate = ShadowHardwareStartGate()
        let first = UUID()
        let second = UUID()
        gate.arm(first)
        var starts = 0
        XCTAssertEqual(gate.startOnce(first) { starts += 1; return true }, true)
        XCTAssertNil(gate.startOnce(first) { starts += 1; return true })
        gate.arm(second)
        gate.revoke(first)
        XCTAssertFalse(gate.permits(first))
        XCTAssertTrue(gate.permits(second))
        XCTAssertNil(gate.startOnce(first) { starts += 1; return true })
        XCTAssertEqual(gate.startOnce(second) { starts += 1; return false }, false)
        XCTAssertNil(gate.startOnce(second) { starts += 1; return true })
        XCTAssertEqual(starts, 2)
    }

    func testUnconditionalRetirementDisablesCurrentRequest() {
        let gate = ShadowHardwareStartGate()
        let id = UUID()
        gate.arm(id)
        gate.revoke()
        XCTAssertFalse(gate.permits(id))
        XCTAssertNil(gate.startOnce(id) { XCTFail("Revoked hardware request started"); return true })
    }
}
