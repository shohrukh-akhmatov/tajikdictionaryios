#if DEBUG
import XCTest
@testable import TajikDictionary

final class TodayPrivateLookupTests: XCTestCase {
    @MainActor
    func testOnlyWholeEnglishAliasAllowsSharedCaseSpaceAndApostropheForms() {
        let aliases = ["I'd try", "another sample"]
        XCTAssertTrue(TodayPrivateLookup.matches("  I’D\u{0085}\u{00A0}TRY\t  ", aliases: aliases))
        XCTAssertTrue(TodayPrivateLookup.matches("another\u{00A0}sample", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("I'd", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("new I'd try", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("I'd trý", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("Iʼd try", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("I'd\u{001C}try", aliases: aliases))
        XCTAssertFalse(TodayPrivateLookup.matches("  ", aliases: aliases))
    }

    @MainActor
    func testTwoCanonicalAliasesMayHaveThreeDistinctReviewedSpellings() {
        XCTAssertEqual(TodayPrivateLookup.canonicalAliases(["I'd try", "I’d try", "I can try"]),
                       Set(["i'd try", "i can try"]))
        XCTAssertNil(TodayPrivateLookup.canonicalAliases(["I'd try", "I'd try", "I can try"]))
        XCTAssertNil(TodayPrivateLookup.canonicalAliases(["I'd try", "I’d try", "'"]))
    }

    @MainActor
    func testDefaultRuntimeDoesNotOfferPrivateRoute() throws {
        let suite = "TodayPrivateLookupTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.mode = .tjRu
        XCTAssertNil(TodayPrivateLookup.currentScope(settings: settings))
        XCTAssertNil(TodayPrivateLookup.match("another sample", settings: settings))
    }
}
#endif
