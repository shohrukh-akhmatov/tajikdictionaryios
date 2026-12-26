import XCTest
@testable import TajikDictionary
final class ContributionLinkTests: XCTestCase {
    func testExactPublicWordOnly() {
        XCTAssertEqual(ContributionLink.url(word: "to try", source: "en", target: "tg")?.absoluteString, "https://jahon.web.app/contributions/#word=to%20try&source=en&target=tg")
        XCTAssertEqual(ContributionLink.url(word: "об", source: "tg", target: "en")?.absoluteString, "https://jahon.web.app/contributions/#word=%D0%BE%D0%B1&source=tg&target=en")
    }
    func testInvalidPrefill() {
        for word in [" ", "a&target=ru", "a#x", "https://a", "a@b", "a1", "a\n", "a\u{202E}", String(repeating: "a", count: 121), "e\u{0301}"] {
            XCTAssertNil(ContributionLink.url(word: word, source: "en", target: "tg"))
        }
        XCTAssertNil(ContributionLink.url(word: "try", source: "en", target: "en"))
        XCTAssertNil(ContributionLink.url(word: "try", source: "fr", target: "tg"))
    }

    func testPublicRouteNeedsNoLearningReceiptButRetiresVisits() {
        let visit = UUID()
        XCTAssertTrue(ContributionLink.admitsPublicRoute(renderedVisit: visit, currentVisit: visit, sameLoad: true, sameDetail: true, foreground: true))
        XCTAssertFalse(ContributionLink.admitsPublicRoute(renderedVisit: visit, currentVisit: UUID(), sameLoad: true, sameDetail: true, foreground: true))
        XCTAssertFalse(ContributionLink.admitsPublicRoute(renderedVisit: visit, currentVisit: visit, sameLoad: false, sameDetail: true, foreground: true))
        XCTAssertFalse(ContributionLink.admitsPublicRoute(renderedVisit: visit, currentVisit: visit, sameLoad: true, sameDetail: false, foreground: true))
        XCTAssertFalse(ContributionLink.admitsPublicRoute(renderedVisit: visit, currentVisit: visit, sameLoad: true, sameDetail: true, foreground: false))
    }
    func testStrictLexicalPrefill() {
        XCTAssertNotNil(ContributionLink.url(word: "l‘amour", source: "en", target: "tg"))
        XCTAssertNotNil(ContributionLink.url(word: "oʻzbek", source: "uz", target: "en"))
        for word in ["a\u{034F}", "a\u{FE0F}", "ʻ", "ʼa", "aʼ", "a  b", "-a", "a—b"] {
            XCTAssertNil(ContributionLink.url(word: word, source: "en", target: "tg"))
        }
    }
}
