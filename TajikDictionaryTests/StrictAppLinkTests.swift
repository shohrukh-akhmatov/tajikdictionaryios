import Foundation
import XCTest
@testable import TajikDictionary

final class StrictAppLinkTests: XCTestCase {
    private func route(_ raw: String) -> AppLinkRoute? {
        URL(string: raw).flatMap(StrictAppLinks.parse)
    }

    func testCanonicalInviteAndLegacyRemainDifferentTypes() {
        for format in AppLinkRoute.InviteFormat.allCases {
            let url = "https://jahon.web.app/duel/ab2-3cd?lang=en&fmt=\(format.rawValue)&ref=ZB-ABC123"
            XCTAssertEqual(route(url), .duel(code: "AB23CD", format: format, referral: "ZB-ABC123"))
            XCTAssertEqual(route("zabonomuz://duel/ab12cd?lang=en&fmt=\(format.rawValue)"),
                           .legacyDuel(code: "AB12CD", format: format))
        }
        XCTAssertEqual(route("tajikdictionary://duel/ab12cd"), .legacyDuel(code: "AB12CD", format: nil))
        XCTAssertNil(route("https://jahon.web.app/duel/AB12CD?lang=en&fmt=classic"))
        XCTAssertNil(route("https://jahon.web.app/duel/ab-23cd?lang=en&fmt=classic"))
        XCTAssertEqual(route("https://jahon.web.app/r/zb-abc123"), .referral("ZB-ABC123"))
        XCTAssertNil(route("zabonomuz://duel/AB23QX"))
        XCTAssertNil(route("zabonomuz://duel/ab12cd?lang=ru"))
    }

    func testRejectUntrustedOriginsPathsAndQueries() {
        let rejects = [
            "http://jahon.web.app/duel/AB23CD?lang=en&fmt=classic",
            "https://jahon.web.app.evil.test/duel/AB23CD?lang=en&fmt=classic",
            "https://evil.test@jahon.web.app/duel/AB23CD?lang=en&fmt=classic",
            "https://jahon.web.app:443/duel/AB23CD?lang=en&fmt=classic",
            "https://JAHON.WEB.APP/duel/AB23CD?lang=en&fmt=classic",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=classic#fragment",
            "https://jahon.web.app/duel/%2541B23CD?lang=en&fmt=classic",
            "https://jahon.web.app/duel/%41B23CD?lang=en&fmt=classic",
            "https://jahon.web.app/duel/../AB23CD?lang=en&fmt=classic",
            "https://jahon.web.app/duel/AB23CD/?lang=en&fmt=classic",
            "https://jahon.web.app/duel/AB23CD?lang=en&lang=en&fmt=classic",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=classic&fmt=three_lives",
            "https://jahon.web.app/duel/AB23CD?lang=ru&fmt=classic",
            "https://jahon.web.app/duel/AB23CD?fmt=classic",
            "https://jahon.web.app/duel/AB23CD?lang=en",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=ranked",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=classic&ref=ZAB-ABC123",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=classic&unknown=x",
            "https://jahon.web.app/duel/AB23CD?lang=en&fmt=%63lassic",
            "https://jahon.web.app/duel/AB23CU?lang=en&fmt=classic",
            "https://other.test/grammar/topic_1",
            "malicious://grammar/topic_1",
            "zabonomuz://entry/12/99",
            "zabonomuz://entry/12?ref=ZB-ABC123",
            "zabonomuz://lookup?q=one&q=two",
            "zabonomuz://lookup?q=",
            "zabonomuz://duels/not-a-board",
            "zabonomuz://duels/",
            "zabonomuz://practice/",
        ]
        for raw in rejects { XCTAssertNil(route(raw), raw) }
    }

    func testReadOnlyRoutesAndDistinctSocialTypes() {
        XCTAssertEqual(route("https://jahon.web.app/w/42?ref=ZB-ABC123"), .canonicalWord(42))
        XCTAssertEqual(route("https://jahon.web.app/w/9223372036854775807"), .canonicalWord(Int64.max))
        for raw in ["0", "01", "-1", "9223372036854775808", "123/a"] {
            XCTAssertNil(route("https://jahon.web.app/w/\(raw)"), raw)
        }
        XCTAssertEqual(route("tajikdictionary://entry/42"), .dictionaryEntry(42))
        XCTAssertEqual(route("zabonomuz://lookup?q=%D1%81%D0%B0%D0%BB%D0%BE%D0%BC"), .lookup("салом"))
        XCTAssertEqual(route("zabonomuz://grammar/topic_1"), .grammar("topic_1"))
        XCTAssertEqual(route("https://zabonomuz.app/watch/clip-1"), .watch("clip-1"))
        XCTAssertEqual(route("zabonomuz://practice"), .practice)
        XCTAssertEqual(route("zabonomuz://duels"), .duelsBoard)
        XCTAssertEqual(route("https://jahon.web.app/r/ZB-ABC123"), .referral("ZB-ABC123"))
        let challenge = WeeklyChallengeEngine.encode(ChallengeCodeData(
            weekIndex: 25, mode: .tjEn, platform: .ios, score: 50, accuracy: 80, streakDays: 5,
            avatarIndex: 1, weeklyXp: 100, senderTag: 123, name: ""
        ))
        XCTAssertEqual(route("https://jahon.web.app/c/\(challenge)"), .weeklyChallenge(challenge))
        XCTAssertEqual(route("https://shohrukh-akhmatov.github.io/tajikdictionary/download/?c=\(challenge)"),
                       .weeklyChallenge(challenge))
        XCTAssertNil(route("https://jahon.web.app/c/TJ1-ABCD-EFGH"))
        XCTAssertNil(route("https://jahon.web.app/c/TJ1-ABCDE?ref=ZB-ABC123"))
        XCTAssertNil(route("https://jahon.web.app/r/ZB-ABC123?"))
    }

    private func fixturePrivateToken() -> String {
        // Synthetic syntax fixture only, not an issued or random capability.
        Data((0..<32).map { UInt8($0) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func testPrivateCallIsDistinctCanonicalFragmentAndRedacted() throws {
        let token = fixturePrivateToken()
        XCTAssertEqual(token.utf8.count, 43)
        let raw = "https://jahon.web.app/duel/private?lang=en&fmt=classic#p-\(token)"
        let parsed = try XCTUnwrap(route(raw))
        guard case .privateCall(let cap) = parsed else { return XCTFail("not private call") }
        XCTAssertEqual(route("https://jahon.web.app/duel/private?fmt=classic&lang=en#p-\(token)"), parsed)
        XCTAssertEqual(String(describing: cap), "<private challenge capability>")
        XCTAssertFalse(String(reflecting: cap).contains(token))
        XCTAssertFalse(String(describing: parsed).contains(token))
        XCTAssertFalse(String(reflecting: parsed).contains(token))
        let built = try XCTUnwrap(StrictAppLinks.canonicalPrivateCallURL(capability: token, isChild: false))
        XCTAssertEqual(built.absoluteString, raw)
        XCTAssertEqual(StrictAppLinks.parse(built), parsed)
        XCTAssertNil(StrictAppLinks.canonicalPrivateCallURL(capability: token, isChild: true))
        // Case is encoded data, not a six-character code to normalize.
        let changedCase = "a" + String(token.dropFirst())
        let other = try XCTUnwrap(route("https://jahon.web.app/duel/private?lang=en&fmt=classic#p-\(changedCase)"))
        guard case .privateCall = other else { return XCTFail("not private call") }
        XCTAssertNotEqual(other, parsed)
        XCTAssertEqual(URLComponents(url: built, resolvingAgainstBaseURL: false)?.path, "/duel/private")
        XCTAssertFalse(URLComponents(url: built, resolvingAgainstBaseURL: false)?.query?.contains(token) ?? true)
    }

    func testPrivateCallRejectsNoncanonicalBearerAndAllOtherFragmentRoutes() {
        let token = fixturePrivateToken()
        let base = "https://jahon.web.app/duel/private"
        let query = "?lang=en&fmt=classic"
        let fragment = "#p-\(token)"
        // For bytes 0...31 the final base64url character is 8. Changing it
        // to 9 keeps payload bits but changes unused padding bits.
        XCTAssertTrue(token.hasSuffix("8"))
        let badPadBits = String(token.dropLast()) + "9"
        let rejects = [
            base + query,
            base + query + "#",
            base + query + "#p-",
            base + query + "#p-\(token)=",
            base + query + "#p-\(token.dropLast())",
            base + query + "#p-\(badPadBits)",
            base + query + "#P-\(token)",
            base + query + "#%70-\(token)",
            base + query + "#p-%41\(token.dropFirst())",
            base + query + fragment + "#extra",
            base + query + "&ref=ZB-ABC123" + fragment,
            base + query + "&lang=en" + fragment,
            base + query + "&fmt=classic" + fragment,
            base + "?lang=en&fmt=three_lives" + fragment,
            base + "?lang=ru&fmt=classic" + fragment,
            base + "?lang=en" + fragment,
            base + "?fmt=classic" + fragment,
            base + "?lang=en&fmt=%63lassic" + fragment,
            base + "/" + query + fragment,
            "https://jahon.web.app/duel/p-\(token)" + query,
            "https://jahon.web.app/duel/p-\(token)" + query + fragment,
            "https://jahon.web.app:443/duel/private" + query + fragment,
            "https://evil.test@jahon.web.app/duel/private" + query + fragment,
            "https://jahon.web.app.evil.test/duel/private" + query + fragment,
            "http://jahon.web.app/duel/private" + query + fragment,
            "zabonomuz://duel/private" + query + fragment,
            "https://jahon.web.app/duel/AB23CD" + query + fragment,
            "https://jahon.web.app/r/ZB-ABC123" + fragment,
            "https://jahon.web.app/w/42" + fragment,
            "zabonomuz://duel/ab12cd" + fragment,
        ]
        for raw in rejects { XCTAssertNil(route(raw), "malformed private or fragment route") }
        XCTAssertNil(StrictAppLinks.canonicalPrivateCallURL(capability: badPadBits, isChild: false))
        XCTAssertNil(StrictAppLinks.canonicalPrivateCallURL(capability: token + "=", isChild: false))
        XCTAssertNil(route("https://jahon.web.app/duel/AB23CD" + query + "#"))
        XCTAssertEqual(route("https://jahon.web.app/duel/AB23CD" + query), .duel(code: "AB23CD", format: .classic, referral: nil))
    }

    func testDormantBuildersStripRetiredReferralForEveryProfileAndRoundTrip() throws {
        let invite = try XCTUnwrap(StrictAppLinks.canonicalDuelURL(code: " ab-23 cd ", format: .threeLives,
                                                                  referral: "ZB-ABC123", isChild: false))
        XCTAssertEqual(StrictAppLinks.parse(invite), .duel(code: "AB23CD", format: .threeLives, referral: nil))
        XCTAssertFalse(invite.absoluteString.contains("ref="))
        XCTAssertNil(StrictAppLinks.canonicalDuelURL(code: "AB23CD", format: .classic, referral: nil, isChild: true))
        XCTAssertNil(StrictAppLinks.canonicalDuelURL(code: "AB12CD", format: .classic, referral: nil, isChild: false))
        for isChild in [true, false] {
            for referral in ["ZB-ABC123", "invalid referral", nil] as [String?] {
                let word = try XCTUnwrap(StrictAppLinks.canonicalWordURL(id: 42, referral: referral, isChild: isChild))
                XCTAssertNil(URLComponents(url: word, resolvingAgainstBaseURL: false)?.query)
                XCTAssertEqual(StrictAppLinks.parse(word), .canonicalWord(42))
            }
        }
        // Old incoming URLs remain safe to classify and never grant any benefit.
        XCTAssertEqual(route("https://jahon.web.app/r/ZB-ABC123"), .referral("ZB-ABC123"))
        XCTAssertEqual(route("https://jahon.web.app/duel/AB23CD?lang=en&fmt=classic&ref=ZB-ABC123"),
                       .duel(code: "AB23CD", format: .classic, referral: "ZB-ABC123"))
        XCTAssertNil(StrictAppLinks.canonicalWordURL(id: 0, referral: nil, isChild: false))
    }
}
