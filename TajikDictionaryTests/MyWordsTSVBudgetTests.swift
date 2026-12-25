import Foundation
import XCTest
@testable import TajikDictionary

final class MyWordsTSVBudgetTests: XCTestCase {
    func testWholeUTF8OutputPreservesExactFieldsAndSeparators() {
        let rows = [["é", "meaning\tstill raw", "tg", ""]]
        let expected = "headword\tmeaning\tlanguage\tstate\né\tmeaning\tstill raw\ttg\t"
        XCTAssertEqual(MyWordsTSV.encode(rows), Data(expected.utf8))
        XCTAssertNil(MyWordsTSV.encode([["only one field"]]))
    }

    func testExactBoundAndOversizedRowFailWithoutPartialPayload() {
        let header = "headword\tmeaning\tlanguage\tstate".utf8.count
        let available = MyWordsTSV.maximumBytes - header - 4
        let exact = Array(repeating: "a", count: available).joined()
        XCTAssertEqual(MyWordsTSV.encode([[exact, "", "", ""]])?.count, MyWordsTSV.maximumBytes)
        XCTAssertNil(MyWordsTSV.encode([[exact + "b", "", "", ""]]))
        XCTAssertNil(MyWordsTSV.encode([["first", "", "", ""], [exact, "", "", ""]]))
        XCTAssertNil(MyWordsTSV.encode([[String(repeating: "é", count: MyWordsTSV.maximumBytes), "", "", ""]]))
    }
}
