import XCTest
@testable import TajikDictionary

final class MyWordsPracticeRouteTests: XCTestCase {
    func testOnlyUnfilteredWholeSavedDeckCanRequestPractice() {
        XCTAssertEqual(MyWordsFilter.allCases, [.saved, .learning, .known])
        XCTAssertTrue(MyWordsFilter.saved.permitsWholeSavedPractice(searchText: " ", hasSavedRows: true))
        XCTAssertFalse(MyWordsFilter.saved.permitsWholeSavedPractice(searchText: "word", hasSavedRows: true))
        XCTAssertFalse(MyWordsFilter.saved.permitsWholeSavedPractice(searchText: "", hasSavedRows: false))
        XCTAssertFalse(MyWordsFilter.learning.permitsWholeSavedPractice(searchText: "", hasSavedRows: true))
        XCTAssertFalse(MyWordsFilter.known.permitsWholeSavedPractice(searchText: "", hasSavedRows: true))
    }
}
