import XCTest
@testable import TajikDictionary
final class ContributionLinkTests: XCTestCase {
    func testExactPublicWordOnly() {
        XCTAssertEqual(ContributionLink.url(word: "to try", source: "en", target: "tg")?.absoluteString, "https://jahon.web.app/contributions/#word=to%20try&source=en&target=tg")
        XCTAssertEqual(ContributionLink.url(word: "об", source: "tg", target: "en")?.absoluteString, "https://jahon.web.app/contributions/#word=%D0%BE%D0%B1&source=tg&target=en")
        XCTAssertFalse(ContributionLink.enabled)
    }
    func testInvalidPrefill() {
        for word in [" ", "a&target=ru", "a#x", "https://a", "a@b", "a1", "a\n", "a\u{202E}", String(repeating: "a", count: 121), "e\u{0301}"] {
            XCTAssertNil(ContributionLink.url(word: word, source: "en", target: "tg"))
        }
        XCTAssertNil(ContributionLink.url(word: "try", source: "en", target: "en"))
        XCTAssertNil(ContributionLink.url(word: "try", source: "fr", target: "tg"))
    }
}
