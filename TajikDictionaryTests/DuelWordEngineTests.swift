import XCTest
@testable import TajikDictionary

final class DuelWordEngineTests: XCTestCase {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadEngine() throws -> DuelWordEngine {
        let url = Self.repoRootURL.appendingPathComponent("shared/dist/duel_lexicon_v2.json")
        return try DuelWordEngine(url: url)
    }

    func testMatchesAllSharedLetterVectors() throws {
        let url = Self.repoRootURL.appendingPathComponent("shared/spec/duel_letter_vectors.json")
        let data = try Data(contentsOf: url)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 49)

        for c in cases {
            let id = c["id"] as? String ?? ""
            let lang = c["lang"] as? String ?? ""
            let word = c["word"] as? String ?? ""
            let expectedValid = try XCTUnwrap(c["expectedValidScript"] as? Bool)
            let res = LetterTransitionEngine.analyze(lang: lang, raw: word)

            XCTAssertEqual(res.valid, expectedValid, "Vector \(id) validity mismatch")
            if !expectedValid {
                if let expReason = c["reason"] as? String {
                    XCTAssertEqual(res.reason?.rawValue, expReason, "Vector \(id) reason mismatch")
                }
            } else {
                XCTAssertEqual(res.norm, c["expectedNorm"] as? String, "Vector \(id) norm")
                XCTAssertEqual(res.start, c["expectedStart"] as? String, "Vector \(id) start")
                XCTAssertEqual(res.next, c["expectedNext"] as? String, "Vector \(id) next")
            }
        }
    }

    func testValidatesLocalMovesInflectionsAndPeerDisputes() throws {
        let engine = try loadEngine()
        XCTAssertTrue(engine.supportsLanguage("en"))
        XCTAssertTrue(engine.supportsLanguage("ru"))
        XCTAssertFalse(engine.supportsLanguage("tg"))

        let ok = engine.validateLocalMove(lang: "en", rawInput: "Apple", requiredLetter: "a", usedLemmaIds: [])
        guard case .accepted(_, _, let appleId, let appleNext, _, _, _, _) = ok else {
            return XCTFail("Expected apple accepted")
        }
        XCTAssertEqual(appleNext, "e")

        let bookRes = engine.validateLocalMove(lang: "en", rawInput: "book", requiredLetter: "b", usedLemmaIds: [])
        guard case .accepted(_, _, let bookId, _, _, _, _, _) = bookRes else {
            return XCTFail("Expected book accepted")
        }
        let booksDup = engine.validateLocalMove(lang: "en", rawInput: "books", requiredLetter: "b", usedLemmaIds: [bookId])
        guard case .rejected(let dupReason, _, _) = booksDup else {
            return XCTFail("Expected books rejected as duplicate lemma")
        }
        XCTAssertEqual(dupReason, .alreadyUsedLemma)

        let mayRes = engine.validateLocalMove(lang: "ru", rawInput: "май", requiredLetter: "м", usedLemmaIds: [])
        guard case .accepted(_, _, _, let mayNext, _, _, _, _) = mayRes else {
            return XCTFail("Expected Russian май accepted")
        }
        XCTAssertEqual(mayNext, "и")

        let peerOk = engine.verifyPeerMove(lang: "en", submittedText: "apple", expectedStartLetter: "a", claimedLemmaEntryId: appleId, claimedNextLetter: "e", usedLemmaIds: [])
        guard case .valid = peerOk else { return XCTFail("Expected peerValid") }

        let peerBad = engine.verifyPeerMove(lang: "en", submittedText: "notarealwordxyz", expectedStartLetter: "n", claimedLemmaEntryId: 999999, claimedNextLetter: "z", usedLemmaIds: [])
        guard case .invalid = peerBad else { return XCTFail("Expected peerInvalid") }
    }

    func testBotDuelAcceptsBareEnglishInfinitives() throws {
        let engine = try loadEngine()
        let move = engine.validateLocalMove(lang: "en", rawInput: "eject", requiredLetter: "e", usedLemmaIds: [])
        guard case .accepted(let norm, let display, let id, let next, let inflected, let pos, _, let fallback) = move else {
            return XCTFail("Expected the dictionary entry 'to eject' to be playable as 'eject'")
        }
        XCTAssertEqual(norm, "eject")
        XCTAssertEqual(display, "eject")
        XCTAssertEqual(pos, "v")
        XCTAssertFalse(inflected)
        XCTAssertEqual(next, "t")
        XCTAssertFalse(fallback)
        let bot = OfflinePracticeBotEngine(engine: engine)
        let reply = try XCTUnwrap(bot.pickReply(lang: "en", requiredLetter: next, usedLemmaIds: [id]))
        XCTAssertEqual(reply.start, "t")

        let repeatMove = engine.validateLocalMove(lang: "en", rawInput: "Eject", requiredLetter: "e", usedLemmaIds: [id])
        guard case .rejected(.alreadyUsedLemma, _, _) = repeatMove else {
            return XCTFail("A repeated verb must still be rejected")
        }
        for word in ["read", "write", "go"] {
            let result = engine.validateLocalMove(lang: "en", rawInput: word, requiredLetter: String(word.prefix(1)), usedLemmaIds: [])
            guard case .accepted = result else { return XCTFail("Expected playable verb: \(word)") }
        }
        for word in ["to eject", "give up", "writed"] {
            let result = engine.validateLocalMove(lang: "en", rawInput: word, requiredLetter: "", usedLemmaIds: [])
            guard case .rejected = result else { return XCTFail("Unexpected playable word: \(word)") }
        }
    }

    func testOfflinePracticeBotFindsChainWords() throws {
        let engine = try loadEngine()
        let bot = OfflinePracticeBotEngine(engine: engine)
        for lang in ["en", "ru"] {
            let opener = try XCTUnwrap(bot.pickOpeningWord(lang: lang, difficulty: .medium))
            var used: Set<Int64> = [opener.id]
            var req = opener.next
            for _ in 0..<5 {
                let reply = try XCTUnwrap(bot.pickReply(lang: lang, requiredLetter: req, usedLemmaIds: used, difficulty: .hard))
                XCTAssertEqual(reply.start, req)
                XCTAssertTrue(used.insert(reply.id).inserted)
                req = reply.next
            }
        }
    }
}
