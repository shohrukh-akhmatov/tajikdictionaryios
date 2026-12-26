import XCTest
@testable import TajikDictionary
final class ContributionLinkTests: XCTestCase {
    func testExactPublicWordOnly() {
        XCTAssertEqual(ContributionLink.url(word: "to try", source: "en", target: "tg", appLanguage: .english)?.absoluteString, "https://jahon.web.app/contributions/?lang=en#word=to%20try&source=en&target=tg")
        XCTAssertEqual(ContributionLink.url(word: "об", source: "tg", target: "en", appLanguage: .english)?.absoluteString, "https://jahon.web.app/contributions/?lang=en#word=%D0%BE%D0%B1&source=tg&target=en")
    }
    func testLocaleQueryIsExactAndIndependentOfPublicWordFragment() throws {
        let locales: [(AppLanguage, String)] = [(.english, "en"), (.russian, "ru"), (.tajik, "tg"), (.uzbek, "uz")]
        for (language, code) in locales {
            let blank = ContributionLink.blankURL(appLanguage: language)
            XCTAssertEqual(blank.absoluteString, "https://jahon.web.app/contributions/?lang=\(code)")
            let wordURL = try XCTUnwrap(ContributionLink.url(word: "to try", source: "en", target: "tg", appLanguage: language))
            XCTAssertEqual(wordURL.absoluteString, "https://jahon.web.app/contributions/?lang=\(code)#word=to%20try&source=en&target=tg")
            let parts = try XCTUnwrap(URLComponents(url: wordURL, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "lang", value: code)])
            XCTAssertEqual(parts.percentEncodedFragment, "word=to%20try&source=en&target=tg")
        }
    }

    func testInvalidPrefill() {
        for word in [" ", "a&target=ru", "a#x", "https://a", "a@b", "a1", "a\n", "a\u{202E}", String(repeating: "a", count: 121), "e\u{0301}"] {
            XCTAssertNil(ContributionLink.url(word: word, source: "en", target: "tg", appLanguage: .english))
        }
        XCTAssertNil(ContributionLink.url(word: "try", source: "en", target: "en", appLanguage: .english))
        XCTAssertNil(ContributionLink.url(word: "try", source: "fr", target: "tg", appLanguage: .english))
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
        XCTAssertNotNil(ContributionLink.url(word: "l‘amour", source: "en", target: "tg", appLanguage: .english))
        XCTAssertNotNil(ContributionLink.url(word: "oʻzbek", source: "uz", target: "en", appLanguage: .english))
        for word in ["a\u{034F}", "a\u{FE0F}", "ʻ", "ʼa", "aʼ", "a  b", "-a", "a—b"] {
            XCTAssertNil(ContributionLink.url(word: word, source: "en", target: "tg", appLanguage: .english))
        }
    }
}
