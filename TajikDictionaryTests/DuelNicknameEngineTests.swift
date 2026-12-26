import Foundation
import XCTest
@testable import TajikDictionary

final class DuelNicknameEngineTests: XCTestCase {
    private func engine() throws -> DuelNicknameEngine {
        try DuelNicknameEngine.loadBundled()
    }

    func testBundledBytesMatchCanonicalFixtureAndEveryPairIsUnique() throws {
        let url = try PortableXCTestResources.app("duel_nickname_words.v1", ext: "json")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(DuelNicknameEngine.gitBlobSHA1(data), "198c85e753bfab8b9abe44396fc2a42a6fd8ecc1")
        let bank = try engine()
        var names = Set<String>()
        for index in 0..<10_000 {
            let value = try XCTUnwrap(bank.compose(pairIndex: index))
            XCTAssertEqual(value.pairIndex, index)
            XCTAssertTrue(names.insert(value.text).inserted)
            XCTAssertEqual(bank.validateGenerated(value.text), value)
            XCTAssertEqual(DuelNicknameEngine.canonicalKey(value.text), value.text.lowercased(),
                           "Canonical generated words must not collide with reserved custom tokens")
            XCTAssertNil(value.suffix)
        }
        XCTAssertEqual(names.count, 10_000)
        XCTAssertEqual(bank.compose(pairIndex: 0)?.text, "Amber Alpaca")
        XCTAssertEqual(bank.compose(pairIndex: 2)?.text, "Amber Acorn")
        XCTAssertNil(bank.validateGenerated("Amber Apple"))
        XCTAssertEqual(DuelNicknameEngine.classifyCustom("Amber Apple"), .invalid)
        XCTAssertEqual(bank.compose(pairIndex: 9999)?.text, "Witty Mountain")
        var changed = data
        changed.append(32)
        XCTAssertThrowsError(try DuelNicknameEngine(fixtureData: changed))
    }

    func testSuffixAndExactGeneratedApprovalRejectLookalikesAndInvalidIndices() throws {
        let bank = try engine()
        for suffix in [0, 1, 42, 9999] {
            let value = try XCTUnwrap(bank.compose(adjectiveIndex: 0, nounIndex: 0, suffix: suffix))
            XCTAssertEqual(value.suffix, suffix)
            XCTAssertEqual(bank.validateGenerated(value.text), value)
            XCTAssertEqual(value.text.utf8.count, "Amber Alpaca".utf8.count + 4)
        }
        XCTAssertEqual(bank.compose(pairIndex: 0, suffix: 0)?.text, "Amber Alpaca0000")
        XCTAssertEqual(bank.compose(pairIndex: 0, suffix: 42)?.text, "Amber Alpaca0042")
        XCTAssertNil(bank.compose(pairIndex: -1))
        XCTAssertNil(bank.compose(pairIndex: 10_000))
        XCTAssertNil(bank.compose(adjectiveIndex: 100, nounIndex: 0))
        XCTAssertNil(bank.compose(adjectiveIndex: 0, nounIndex: -1))
        XCTAssertNil(bank.compose(pairIndex: 0, suffix: -1))
        XCTAssertNil(bank.compose(pairIndex: 0, suffix: 10_000))
        for invalid in ["amber Alpaca", "Amber alpaca", "Amber  Alpaca", " Amber Alpaca",
                        "Amber Alpaca ", "Amber Alpaca1", "Amber Alpaca12345", "Amber Alpaca١٢٣٤",
                        "Amber Unicorn", "Amber\tAlpaca", "Amber Alpaca\n", "Amber Alpaca0000x"] {
            XCTAssertNil(bank.validateGenerated(invalid), invalid)
        }
    }

    func testRegenerationMappingIsUniformBijectionExcludingExactPriorPair() throws {
        let bank = try engine()
        for previous in [0, 1234, 9999] {
            let mapped = (0..<9999).compactMap { DuelNicknameEngine.replacementPair(excluding: previous, draw: $0) }
            XCTAssertEqual(mapped.count, 9999)
            XCTAssertEqual(Set(mapped).count, 9999)
            XCTAssertFalse(mapped.contains(previous))
            XCTAssertTrue(mapped.allSatisfy { (0..<10_000).contains($0) })
            let prior = try XCTUnwrap(bank.compose(pairIndex: previous, suffix: 42))
            for _ in 0..<32 {
                let next = try XCTUnwrap(bank.regenerate(excluding: prior.text))
                XCTAssertNotEqual(next.pairIndex, previous)
                XCTAssertNil(next.suffix)
                XCTAssertEqual(bank.validateGenerated(next.text), next)
            }
        }
        XCTAssertNil(DuelNicknameEngine.replacementPair(excluding: -1, draw: 0))
        XCTAssertNil(DuelNicknameEngine.replacementPair(excluding: 0, draw: 9999))
        for prior in ["Unknown Name", "@invalid", ""] {
            let generated = try XCTUnwrap(bank.regenerate(excluding: prior))
            XCTAssertEqual(bank.validateGenerated(generated.text), generated)
        }
        let random = try XCTUnwrap(bank.generate(includingSuffix: true))
        XCTAssertNotNil(random.suffix)
        XCTAssertEqual(bank.validateGenerated(random.text), random)
    }

    func testCustomSyntaxNeverConfersPublicApproval() {
        for value in ["Ab A", "Shoh", "Clever Fox", "Alice1234", "A1234B1234", "Amber Alpaca0000", "abcdefghijkl"] {
            XCTAssertEqual(DuelNicknameEngine.classifyCustom(value), .reviewRequired, value)
        }
        for value in ["", " ", "A", "A Fox", " Alice", "Alice ", "Alice  Fox", "A B C", "123Alice", "abcdefghijklM",
                      "A12345", "Alice12345", "1234567890", "@Alice", "Alice@example", "www.example",
                      "Alice-Fox", "Alice_Fox", "+1234", "Аlice", "Alice\nFox", "Alice\tFox",
                      "Alice\u{200B}Fox", String(repeating: "x", count: 10_000)] {
            XCTAssertEqual(DuelNicknameEngine.classifyCustom(value), .invalid, value)
        }
        for token in ["admin", "administrator", "support", "official", "moderator", "system",
                      "jahon", "shohlabs", "firebase", "google", "apple", "owner", "bot", "staff", "team"] {
            XCTAssertEqual(DuelNicknameEngine.classifyCustom(token.uppercased()), .invalid)
            XCTAssertEqual(DuelNicknameEngine.classifyCustom("Clever " + token + "1"), .invalid)
        }
    }
    func testCooldownAdvisoryIsOncePerFourteenDaysWithoutClaimingServerSuccess() {
        typealias Engine = DuelNicknameEngine
        let savedAt: Int64 = 1_800_000_000_000
        let cutoff = savedAt + Engine.changeCooldownMs
        XCTAssertEqual(Engine.changeCooldownMs, 14 * 24 * 60 * 60 * 1000)
        XCTAssertEqual(Engine.canonicalKey("Amber Alpaca0000"), "amber alpaca0000")
        XCTAssertEqual(Engine.canonicalKey("AMBER Alpaca0000"), "amber alpaca0000")
        XCTAssertNil(Engine.canonicalKey("Amber  Alpaca"))
        XCTAssertEqual(Engine.changeAdvisory(proposed: "Clever Fox", confirmedCurrent: nil,
            serverNextChangeAtMs: nil, localNowMs: nil), .initialPreviewOnly)
        XCTAssertEqual(Engine.changeAdvisory(proposed: "AMBER Alpaca", confirmedCurrent: "Amber Alpaca",
            serverNextChangeAtMs: nil, localNowMs: nil), .unchanged)
        for time in [savedAt - 1000, savedAt, cutoff - 1] {
            XCTAssertEqual(Engine.changeAdvisory(proposed: "Clever Fox", confirmedCurrent: "Amber Alpaca",
                serverNextChangeAtMs: cutoff, localNowMs: time), .wait(untilMs: cutoff))
        }
        XCTAssertEqual(Engine.changeAdvisory(proposed: "Clever Fox", confirmedCurrent: "Amber Alpaca",
            serverNextChangeAtMs: cutoff, localNowMs: cutoff), .mayRequest)
        XCTAssertEqual(Engine.changeAdvisory(proposed: "Clever Fox", confirmedCurrent: "Amber Alpaca",
            serverNextChangeAtMs: nil, localNowMs: cutoff), .unknown)
        XCTAssertEqual(Engine.changeAdvisory(proposed: "Clever Fox", confirmedCurrent: "Amber Alpaca",
            serverNextChangeAtMs: -1, localNowMs: cutoff), .unknown)
        XCTAssertEqual(Engine.changeAdvisory(proposed: "Admin", confirmedCurrent: "Amber Alpaca",
            serverNextChangeAtMs: cutoff, localNowMs: cutoff), .invalid)
    }

}
