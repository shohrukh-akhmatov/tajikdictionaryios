import Foundation
import XCTest
@testable import TajikDictionary

final class SearchWordShortcutURLTests: XCTestCase {
    func testReservedCharactersUnicodeAndPercentRemainOneExactLookupValue() throws {
        for query in ["rock & roll", "a=b?c#d", "C++", "100% correct", "калима", "oʻzbek", "cafe\u{301}", "%26"] {
            let url = try XCTUnwrap(SearchWordShortcutURL.make(query))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.queryItems?.count, 1)
            XCTAssertEqual(components.queryItems?.first?.name, "q")
            guard case let .lookup(parsed)? = StrictAppLinks.parse(url) else {
                XCTFail("Strict lookup parser rejected valid query")
                continue
            }
            XCTAssertEqual(Array(parsed.utf8), Array(query.utf8))
        }
    }

    func testExistingStrictParserSizeBlankAndControlBoundariesRemain() throws {
        XCTAssertNil(SearchWordShortcutURL.make(nil))
        XCTAssertNil(SearchWordShortcutURL.make(""))
        XCTAssertNil(SearchWordShortcutURL.make("   "))
        XCTAssertNil(SearchWordShortcutURL.make("word\nother"))
        XCTAssertNil(SearchWordShortcutURL.make("word\u{0}"))
        XCTAssertNotNil(SearchWordShortcutURL.make(String(repeating: "a", count: 256)))
        XCTAssertNil(SearchWordShortcutURL.make(String(repeating: "a", count: 257)))
        XCTAssertNotNil(SearchWordShortcutURL.make(String(repeating: "я", count: 128)))
        XCTAssertNil(SearchWordShortcutURL.make(String(repeating: "я", count: 129)))
        XCTAssertNil(SearchWordShortcutURL.make(String(repeating: " ", count: 20_000)))
        XCTAssertNil(SearchWordShortcutURL.make(String(repeating: "é", count: 10_000)))
    }
}
