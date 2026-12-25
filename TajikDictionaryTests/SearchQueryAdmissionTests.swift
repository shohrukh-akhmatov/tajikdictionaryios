import Foundation
import XCTest
@testable import TajikDictionary

final class SearchQueryAdmissionTests: XCTestCase {
    func testRawUTF8BudgetRejectsBeforeReceiptCopy() {
        XCTAssertTrue(SearchFrameReceipt.permitsQuery(String(repeating: "a", count: 4000)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: "a", count: 4001)))
        XCTAssertTrue(SearchFrameReceipt.permitsQuery(String(repeating: "é", count: 2000)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: "é", count: 2001)))
        XCTAssertFalse(SearchFrameReceipt.permitsQuery(String(repeating: " ", count: 4001)))
        let activation = UUID()
        let receipt = SearchFrameReceipt(generation: UUID(), queryBytes: Data("word".utf8),
                                         mode: .tjEn, modeActivation: activation)
        XCTAssertFalse(receipt.matches(query: String(repeating: "a", count: 4001),
                                       mode: .tjEn, modeActivation: activation))
        XCTAssertTrue(receipt.matches(query: "word", mode: .tjEn, modeActivation: activation))
    }
}
