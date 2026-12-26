import XCTest
@testable import TajikDictionary

final class KeyboardScrollGenerationTests: XCTestCase {
    func testLatestDebouncedRequestOwnsOnlyExactMountedGeneration() throws {
        var gate = KeyboardScrollGeneration()
        XCTAssertNil(gate.issue())
        gate.mount()
        let first = try XCTUnwrap(gate.issue())
        XCTAssertTrue(gate.owns(first))
        let second = try XCTUnwrap(gate.issue())
        XCTAssertFalse(gate.owns(first))
        XCTAssertTrue(gate.owns(second))
        gate.invalidate() // input scope changed, focus lost, or keyboard hid
        XCTAssertFalse(gate.owns(second))
        let third = try XCTUnwrap(gate.issue())
        XCTAssertTrue(gate.owns(third))
    }

    func testDisappearAndSameViewReturnCannotReviveOldEffect() throws {
        var gate = KeyboardScrollGeneration()
        gate.mount()
        let leaving = try XCTUnwrap(gate.issue())
        gate.unmount()
        XCTAssertFalse(gate.owns(leaving))
        XCTAssertNil(gate.issue())
        gate.mount()
        let returned = try XCTUnwrap(gate.issue())
        XCTAssertFalse(gate.owns(leaving))
        XCTAssertTrue(gate.owns(returned))
    }
}
