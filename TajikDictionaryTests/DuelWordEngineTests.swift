import XCTest
@testable import TajikDictionary

final class DuelWordEngineTests: XCTestCase {
    private func loadEngine() throws -> DuelWordEngine {
        let url = try PortableXCTestResources.app("duel_lexicon_v2", ext: "json")
        return try DuelWordEngine(url: url)
    }

    func testMatchesAllSharedLetterVectors() throws {
        let url = try PortableXCTestResources.vector("duel_letter_vectors", ext: "json")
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

extension DuelWordEngineTests {
    func testEnglishOriginalInputMustBeASCIIBeforeNormalization() throws {
        let engine = try loadEngine()
        let invalid = [
            " apple", "apple  ", "app le", "apple\n", "\tapple", "a\u{0301}pple", "ápple",
            "аpple", "apple0", "apple\u{200B}", "𝖆pple", ""
        ]
        for input in invalid {
            let result = engine.validateLocalMove(lang: "en", rawInput: input,
                                                  requiredLetter: "a", usedLemmaIds: [])
            guard case .rejected(.invalidScript, _, _) = result else {
                return XCTFail("Expected invalid script for \(input.debugDescription)")
            }
            let peer = engine.verifyPeerMove(lang: "en", submittedText: input, expectedStartLetter: "a",
                                             claimedLemmaEntryId: nil, claimedNextLetter: "",
                                             usedLemmaIds: [])
            guard case .invalid(let reason) = peer else {
                return XCTFail("Expected invalid peer input")
            }
            XCTAssertEqual(reason, DuelRejectReason.invalidScript.rawValue)
        }
        guard case .accepted = engine.validateLocalMove(lang: "en", rawInput: "Apple",
                                                        requiredLetter: "a", usedLemmaIds: []) else {
            return XCTFail("Expected ASCII Apple to remain accepted")
        }
        guard case .accepted(let norm, _, _, _, _, _, _, _) = engine.validateLocalMove(
            lang: "en", rawInput: "Apple ", requiredLetter: "a", usedLemmaIds: []
        ) else {
            return XCTFail("Expected single trailing ASCII space to be accepted")
        }
        XCTAssertEqual(norm, "apple")
    }

    func testDuelTurnDurationsAndDownloadURLFallback() {
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "per_turn_60s"), 60)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "per_turn_45s"), 45)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "per_turn_30s"), 30)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "unknown"), 45)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "untimed"), 0)

        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "en-US").absoluteString, "https://jahon.web.app/download/?lang=en")
        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "tg-TJ").absoluteString, "https://jahon.web.app/download/?lang=tg")
        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "ru-RU").absoluteString, "https://jahon.web.app/download/?lang=ru")
        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "uz_UZ").absoluteString, "https://jahon.web.app/download/?lang=uz")
        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "fr-FR").absoluteString, "https://jahon.web.app/download/?lang=ru")
        XCTAssertEqual(AppLinks.downloadURL(forLanguageCode: "").absoluteString, "https://jahon.web.app/download/?lang=ru")
    }

    func testOpaqueFormIdRoundTripForBaseAndInflectedForms() throws {
        let engine = try loadEngine()
        guard case .accepted(let baseNorm, let baseDisp, let baseId, let baseNext, let baseInf, _, _, _) =
            engine.validateLocalMove(lang: "en", rawInput: "apple", requiredLetter: "a", usedLemmaIds: []) else {
            return XCTFail("Expected apple to be accepted")
        }
        XCTAssertFalse(baseInf)
        let baseFormId = engine.opaqueFormId(lang: "en", normWord: baseNorm, lemmaEntryId: baseId, isInflectedForm: baseInf)
        XCTAssertEqual(baseFormId, "en:w:\(baseId)")
        let resolvedBase = try XCTUnwrap(engine.resolveApprovedForm(lang: "en", formIdOrText: baseFormId, lemmaEntryId: baseId))
        XCTAssertEqual(resolvedBase.normWord, baseNorm)
        XCTAssertEqual(resolvedBase.displayWord, baseDisp)
        if case .invalid(let r) = engine.verifyPeerMove(
            lang: "en", submittedText: resolvedBase.normWord, expectedStartLetter: "a",
            claimedLemmaEntryId: baseId, claimedNextLetter: baseNext, usedLemmaIds: []
        ) {
            XCTFail("Resolved base form should verify cleanly, got \(r)")
        }

        guard case .accepted(let infNorm, _, let infId, let infNext, let isInf, _, _, _) =
            engine.validateLocalMove(lang: "en", rawInput: "books", requiredLetter: "b", usedLemmaIds: []) else {
            return XCTFail("Expected inflected books to be accepted")
        }
        XCTAssertTrue(isInf)
        let infFormId = engine.opaqueFormId(lang: "en", normWord: infNorm, lemmaEntryId: infId, isInflectedForm: isInf)
        XCTAssertTrue(infFormId.hasPrefix("en:i:\(infId):"), "Unexpected inflection formId \(infFormId)")
        let resolvedInf = try XCTUnwrap(engine.resolveApprovedForm(lang: "en", formIdOrText: infFormId, lemmaEntryId: infId))
        XCTAssertEqual(resolvedInf.normWord, "books")
        XCTAssertEqual(infNext, "s")
        XCTAssertNil(engine.resolveApprovedForm(lang: "en", formIdOrText: "en:w:999999999", lemmaEntryId: 999999999))
    }

    func testBotCanMissWithoutFabricatingAnInvalidWord() throws {
        let bot = OfflinePracticeBotEngine(engine: try loadEngine())
        for difficulty in BotDifficulty.allCases {
            func plan(_ turn: Int, roll: Double, letter: String = "s") -> BotTurn {
                bot.planTurn(lang: "en", requiredLetter: letter, usedLemmaIds: [],
                             difficulty: difficulty, minLength: 3, topicFilter: "",
                             turn: turn, recallRoll: roll, hesitation: 0.5)
            }
            XCTAssertNotNil(plan(1, roll: 0).word)
            XCTAssertNotNil(plan(2, roll: 0).word)
            let miss = plan(3, roll: 0)
            XCTAssertNil(miss.word)
            XCTAssertFalse(miss.exhausted)
            XCTAssertEqual(LocalBotNoReplyReason(exhausted: miss.exhausted).rawValue, "bot_timeout")
            XCTAssertEqual(miss.delay, 9)
            XCTAssertNotNil(plan(3, roll: 0.99).word)
            let exhausted = plan(1, roll: 0.99, letter: "!")
            XCTAssertTrue(exhausted.exhausted)
            XCTAssertNil(exhausted.word)
            XCTAssertEqual(LocalBotNoReplyReason(exhausted: exhausted.exhausted).rawValue, "bot_out_of_words")
        }
        XCTAssertNil(LocalBotNoReplyReason(rawValue: "timeout")) // A human timeout is a different outcome.
        let probabilities = BotDifficulty.allCases.map { $0.missChance(turn: 5, choices: 50) }
        XCTAssertGreaterThan(probabilities[0], probabilities[1])
        XCTAssertGreaterThan(probabilities[1], probabilities[2])
        XCTAssertGreaterThan(probabilities[2], probabilities[3])
    }

    func testLongerWordsAndScarceLettersTakeMoreTime() {
        for difficulty in BotDifficulty.allCases {
            let quick = difficulty.delay(letters: 4, choices: 100, hesitation: 0)
            let longer = difficulty.delay(letters: 9, choices: 100, hesitation: 0)
            let scarce = difficulty.delay(letters: 9, choices: 3, hesitation: 0)
            let slow = difficulty.delay(letters: 9, choices: 3, hesitation: 1)
            XCTAssertGreaterThan(quick, 2)
            XCTAssertGreaterThan(longer, quick)
            XCTAssertGreaterThan(scarce, longer)
            XCTAssertGreaterThan(slow, scarce)
            XCTAssertLessThan(difficulty.delay(letters: 30, choices: 1, hesitation: 1), 15)
        }
    }

    func testRandomBotResponsesRespectPracticeRules() throws {
        let engine = try loadEngine()
        let bot = OfflinePracticeBotEngine(engine: engine)
        for (lang, topic) in [("en","food"), ("en","ielts"), ("ru","torfl"), ("ru","travel")] {
            let opener = try XCTUnwrap(bot.pickOpeningWord(lang: lang, topicFilter: topic))
            guard case .accepted = engine.validateLocalMove(
                lang: lang, rawInput: opener.norm, requiredLetter: opener.start,
                usedLemmaIds: [], minLength: 3, topicFilter: topic
            ) else { return XCTFail("Opening outside selected rules") }
        }
        XCTAssertNil(bot.pickOpeningWord(lang: "en", topicFilter: "missing_topic"))
        for difficulty in BotDifficulty.allCases {
            var used = Set<Int64>()
            for _ in 0..<30 {
                let plan = bot.planTurn(lang: "en", requiredLetter: "s", usedLemmaIds: used,
                                        difficulty: difficulty, minLength: 5, topicFilter: "",
                                        turn: 5, recallRoll: 0.99)
                let entry = try XCTUnwrap(plan.word)
                XCTAssertGreaterThanOrEqual(entry.norm.count, 5)
                XCTAssertLessThanOrEqual(entry.norm.count, difficulty.preferredLength.upperBound + 1)
                XCTAssertEqual(entry.start, "s")
                XCTAssertTrue(used.insert(entry.id).inserted)
            }
        }
    }
}

final class LocalDuelDeadlineTests: XCTestCase {
    private func adjudicate(now: TimeInterval, deadline: TimeInterval = 100,
                            local: Bool = true, myTurn: Bool = true, botThinking: Bool = false,
                            ongoing: Bool = true, threeLives: Bool = false,
                            lives: Int = 3, duration: TimeInterval = 15) -> LocalDuelDeadline.Outcome {
        LocalDuelDeadline.adjudicate(now: now, deadline: deadline, local: local,
            myTurn: myTurn, botThinking: botThinking, ongoing: ongoing,
            threeLives: threeLives, lives: lives, duration: duration)
    }

    func testStrictGraceBoundaryAndExpiredSubmit() {
        let lastAllowed = 100 + LocalDuelDeadline.grace
        XCTAssertEqual(adjudicate(now: 99), .unchanged)
        XCTAssertEqual(adjudicate(now: 100), .unchanged)
        XCTAssertEqual(adjudicate(now: lastAllowed), .unchanged)
        XCTAssertEqual(adjudicate(now: lastAllowed.nextUp), .timeout(remaining: 3))
    }

    func testTimerEligibilityOnlyRunsForCurrentTimedPlayerTurn() {
        let launch = UUID()
        func key(local: Bool = true, started: Int? = 2, round: Int = 2, turn: Int = 3,
                 player: Bool = true, thinking: Bool = false, ongoing: Bool = true,
                 deadline: TimeInterval = 100, duration: TimeInterval = 15,
                 launchID: UUID? = nil) -> LocalDuelTimerKey? {
            LocalDuelTimerKey.eligible(launchID: launchID ?? launch, round: round,
                startedRound: started, turnSeq: turn, local: local, myTurn: player,
                botThinking: thinking, ongoing: ongoing, deadline: deadline, duration: duration)
        }
        let active = key()
        XCTAssertNotNil(active)
        XCTAssertNil(key(local: false))
        XCTAssertNil(key(started: nil))
        XCTAssertNil(key(started: 1))
        XCTAssertNil(key(player: false))
        XCTAssertNil(key(thinking: true))
        XCTAssertNil(key(ongoing: false))
        XCTAssertNil(key(deadline: 0))
        XCTAssertNil(key(deadline: -1))
        XCTAssertNil(key(duration: 0), "Untimed policy cannot reuse a positive stale deadline")
        XCTAssertNil(key(deadline: .infinity))
        XCTAssertNil(key(duration: .infinity))
        XCTAssertNil(key(deadline: .nan))
        XCTAssertNil(key(duration: .nan))
        XCTAssertNotEqual(active, key(turn: 5))
        XCTAssertNotEqual(active, key(started: 3, round: 3))
        XCTAssertNotEqual(active, key(launchID: UUID()))
    }

    func testTimerKeyStaysStableForSameTurnLifeRolloverAndUsesExistingDeadlineAdjudication() {
        let launch = UUID()
        func key(_ deadline: TimeInterval, ongoing: Bool = true) -> LocalDuelTimerKey? {
            LocalDuelTimerKey.eligible(launchID: launch, round: 1, startedRound: 1,
                turnSeq: 3, local: true, myTurn: true, botThinking: false,
                ongoing: ongoing, deadline: deadline, duration: 15)
        }
        let active = key(100)
        XCTAssertNotNil(active)
        let now = 101.0
        XCTAssertEqual(adjudicate(now: 100 + LocalDuelDeadline.grace, threeLives: true), .unchanged)
        XCTAssertEqual(adjudicate(now: now, threeLives: true), .lifeLost(remaining: 2, nextDeadline: 116))
        XCTAssertEqual(active, key(116), "A life rollover continues the same timer task")
        XCTAssertEqual(adjudicate(now: now, deadline: 116, threeLives: true, lives: 2), .unchanged)
        XCTAssertNil(key(0, ongoing: false))
    }

    func testThreeLivesSingleLossNewDeadlineAndTerminal() {
        let now: TimeInterval = 101
        XCTAssertEqual(adjudicate(now: now, threeLives: true), .lifeLost(remaining: 2, nextDeadline: 116))
        XCTAssertEqual(adjudicate(now: now, deadline: 116, threeLives: true, lives: 2), .unchanged)
        XCTAssertEqual(adjudicate(now: 117, deadline: 116, threeLives: true, lives: 2),
                       .lifeLost(remaining: 1, nextDeadline: 132))
        XCTAssertEqual(adjudicate(now: 133, deadline: 132, threeLives: true, lives: 1),
                       .timeout(remaining: 0))
        XCTAssertEqual(adjudicate(now: 133, deadline: 0, ongoing: false, threeLives: true, lives: 0), .unchanged)
    }

    func testNoExpiryOutsideActiveLocalTimedPlayerTurn() {
        XCTAssertEqual(adjudicate(now: 200, deadline: 0), .unchanged)
        XCTAssertEqual(adjudicate(now: 200, local: false), .unchanged)
        XCTAssertEqual(adjudicate(now: 200, myTurn: false), .unchanged)
        XCTAssertEqual(adjudicate(now: 200, botThinking: true), .unchanged)
        XCTAssertEqual(adjudicate(now: 200, ongoing: false), .unchanged)
    }

    func testRenderedReceiptCannotTransferAcrossTurnLifeOrRestart() {
        let old = LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 3, deadline: 100)
        XCTAssertEqual(old, LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 3, deadline: 100))
        XCTAssertNotEqual(old, LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 2, deadline: 116))
        XCTAssertNotEqual(old, LocalDuelTurnReceipt(round: 1, turnSeq: 5, lives: 3, deadline: 100))
        XCTAssertNotEqual(old, LocalDuelTurnReceipt(round: 2, turnSeq: 3, lives: 3, deadline: 100))
    }
}


extension DuelWordEngineTests {
    func testEscalatingMinimumFollowsCompletedHeaderSequence() {
        let cases: [(Int, Int, Int)] = [
            (1, 2, 2), (11, 2, 2), (12, 2, 4), (13, 4, 4),
            (23, 4, 4), (24, 4, 5), (25, 5, 5)
        ]
        for (eventSeq, eventMinimum, nextMinimum) in cases {
            XCTAssertEqual(DuelWordEngine.minimumWordLengthForObservedEvent(
                matchFormat: "escalating", eventSeq: eventSeq), eventMinimum)
            XCTAssertEqual(DuelWordEngine.minimumWordLengthAfterAcceptedEvents(
                matchFormat: "escalating", completedEvents: eventSeq), nextMinimum)
            XCTAssertEqual(DuelWordEngine.minimumWordLengthForObservedEvent(
                matchFormat: "classic", eventSeq: eventSeq), 2)
        }
        XCTAssertNil(DuelWordEngine.minimumWordLengthForObservedEvent(matchFormat: "escalating", eventSeq: 0))
        XCTAssertNil(DuelWordEngine.minimumWordLengthForObservedEvent(matchFormat: "escalating", eventSeq: Int.min))
        XCTAssertEqual(DuelWordEngine.minimumWordLengthForObservedEvent(matchFormat: "escalating", eventSeq: Int.max), 5)
        XCTAssertEqual(DuelWordEngine.minimumWordLengthAfterAcceptedEvents(
            matchFormat: "three_lives", completedEvents: 24, currentMinLength: 3), 3)
    }

    func testLocalAcceptanceUsesCurrentMinimumButFallbackUsesFutureMinimum() throws {
        // Synthetic lexicon: x has only a two-letter reply; n has only a
        // four-letter reply. The only five-letter reply starts with a.
        // This verifies the actual decoder/validator without production data.
        let data = Data("""
        {
          "lexicon_version":"synthetic","rule_version":"synthetic",
          "words":{"en":[
            [1,"ax","a","x",1,"n"],[2,"xi","x","i",1,"n"],
            [3,"ice","i","e",1,"n"],[4,"apple","a","e",1,"n"],
            [5,"yarn","y","n",1,"n"],[6,"near","n","r",1,"n"]
          ]},
          "inflections":{"en":[["ix",3,"x"]]}
        }
        """.utf8)
        let engine = try DuelWordEngine(data: data)
        for (input, required, expectedID, isInflected) in [
            ("ax", "a", Int64(1), false), ("ix", "i", Int64(3), true)
        ] {
            let current = engine.validateLocalMove(lang: "en", rawInput: input,
                requiredLetter: required, usedLemmaIds: [], minLength: 2)
            guard case .accepted(_, _, let oldID, let oldLetter, let oldInflected, _, _, let oldFallback) = current else {
                return XCTFail("Expected valid current-minimum word")
            }
            XCTAssertEqual(oldID, expectedID)
            XCTAssertEqual(oldLetter, "x")
            XCTAssertEqual(oldInflected, isInflected)
            XCTAssertFalse(oldFallback)
            XCTAssertTrue(engine.candidatesForLetter(lang: "en", startLetter: oldLetter,
                usedLemmaIds: [expectedID], minLength: 4).isEmpty)

            let crossing = engine.validateLocalMove(lang: "en", rawInput: input,
                requiredLetter: required, usedLemmaIds: [], minLength: 2,
                nextMinLength: 4)
            guard case .accepted(_, _, let newID, let newLetter, let newInflected, _, _, let newFallback) = crossing else {
                return XCTFail("New minimum must not reject the crossing word")
            }
            XCTAssertEqual(newID, expectedID)
            XCTAssertEqual(newInflected, isInflected)
            XCTAssertTrue(newFallback)
            XCTAssertNotEqual(newLetter, oldLetter)
            XCTAssertFalse(engine.candidatesForLetter(lang: "en", startLetter: newLetter,
                usedLemmaIds: [expectedID], minLength: 4).isEmpty)

            guard case .rejected(.belowMinLength, _, _) = engine.validateLocalMove(lang: "en",
                rawInput: input, requiredLetter: required, usedLemmaIds: [], minLength: 4,
                nextMinLength: 4) else {
                return XCTFail("The next event must reject that same short word")
            }
        }

        // The observed move uses the preceding header threshold as well.
        let boundaryCases: [(String, String, String, Int64, Int)] = [
            ("ax", "a", "x", 1, 12), ("yarn", "y", "n", 5, 24)
        ]
        for (input, required, claimedNext, id, sequence) in boundaryCases {
            let before = try XCTUnwrap(DuelWordEngine.minimumWordLengthForObservedEvent(
                matchFormat: "escalating", eventSeq: sequence))
            let after = try XCTUnwrap(DuelWordEngine.minimumWordLengthForObservedEvent(
                matchFormat: "escalating", eventSeq: sequence + 1))
            guard case .valid = engine.verifyPeerMove(lang: "en", submittedText: input,
                expectedStartLetter: required, claimedLemmaEntryId: id, claimedNextLetter: claimedNext,
                usedLemmaIds: [], minLength: before) else {
                return XCTFail("The boundary event is valid under the preceding header")
            }
            guard case .invalid(let reason) = engine.verifyPeerMove(lang: "en", submittedText: input,
                expectedStartLetter: required, claimedLemmaEntryId: id, claimedNextLetter: claimedNext,
                usedLemmaIds: [], minLength: after) else {
                return XCTFail("The next event requires the raised minimum")
            }
            XCTAssertEqual(reason, DuelRejectReason.belowMinLength.rawValue)
        }

        guard case .accepted(_, _, let yarnID, let nextLetter, _, _, _, let fallback) =
            engine.validateLocalMove(lang: "en", rawInput: "yarn", requiredLetter: "y",
                usedLemmaIds: [], minLength: 4, nextMinLength: 5) else {
            return XCTFail("Event 24 still accepts a four-letter word")
        }
        XCTAssertEqual(nextLetter, "a")
        XCTAssertTrue(fallback)
        XCTAssertFalse(engine.candidatesForLetter(lang: "en", startLetter: nextLetter,
            usedLemmaIds: [yarnID], minLength: 5).isEmpty)
        guard case .rejected(.belowMinLength, _, _) =
            engine.validateLocalMove(lang: "en", rawInput: "yarn", requiredLetter: "y",
                usedLemmaIds: [], minLength: 5, nextMinLength: 5) else {
            return XCTFail("Event 25 requires five letters")
        }
    }

    func testLocalDuelInputAdmissionBoundsRawPasteBeforeTrimming() throws {
        let edge = String(repeating: "a", count: 4_000)
        XCTAssertTrue(LocalDuelInputAdmission.canSubmit(edge))
        XCTAssertEqual(LocalDuelInputAdmission.submittedWord(edge, language: "en"), edge)
        XCTAssertFalse(LocalDuelInputAdmission.canSubmit(edge + " "))
        XCTAssertNil(LocalDuelInputAdmission.submittedWord(edge + " ", language: "en"))
        let multibyte = String(repeating: "ӯ", count: 2_000)
        XCTAssertTrue(LocalDuelInputAdmission.canSubmit(multibyte))
        XCTAssertNil(LocalDuelInputAdmission.submittedWord(multibyte + " ", language: "tg"))
        XCTAssertFalse(LocalDuelInputAdmission.canSubmit(String(repeating: " ", count: 4_001)))
        XCTAssertNil(LocalDuelInputAdmission.submittedWord(String(repeating: " ", count: 4_001), language: "en"))
        // The ordinary English trailing-space and other-language trim rules remain unchanged.
        XCTAssertEqual(LocalDuelInputAdmission.submittedWord("word ", language: "en"), "word")
        XCTAssertEqual(LocalDuelInputAdmission.submittedWord("word  ", language: "en"), "word  ")
        XCTAssertEqual(LocalDuelInputAdmission.submittedWord("  калима  ", language: "tg"), "калима")
        XCTAssertTrue(LocalDuelInputAdmission.canSubmit("word"))
    }


    func testDuelGlossPairMatchesAndroidAndUsesUzbekEnglish() {
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "en", studyMode: .uzEn), .uzEn)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "en", studyMode: .uzRu), .uzEn)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "en", studyMode: .ruEn), .ruEn)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "en", studyMode: .tjRu), .tjEn)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "ru", studyMode: .uzEn), .uzRu)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "ru", studyMode: .ruEn), .ruEn)
        XCTAssertEqual(DuelGlossPair.mode(duelLanguage: "ru", studyMode: .tjEn), .tjRu)
    }

    func testDuelGlossRequestRejectsSameSizeReplacementAndRetiredScope() {
        let repo = NSObject(), other = NSObject(), launch = UUID()
        func scope(repository: NSObject? = nil, mode: DictionaryMode = .uzEn,
                   online: Bool = false, round: Int = 1, match: String? = nil,
                   launchID: UUID? = nil) -> DuelGlossScope {
            .init(repositoryID: ObjectIdentifier(repository ?? repo), mode: mode, online: online,
                  launchID: launchID ?? launch, localRound: round, matchID: match)
        }
        let request = DuelGlossRequest(scope: scope(), lemmaIDs: [nil, 0, 1, 1, 2, -1])
        XCTAssertEqual(request.visibleIDs, [1, 2])
        XCTAssertTrue(request.admits(.init(scope: scope(), lemmaIDs: [1, 2]), id: 2))
        XCTAssertFalse(request.admits(.init(scope: scope(), lemmaIDs: [1, 3]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(), lemmaIDs: [2, 1]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(mode: .tjEn), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(repository: other), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(round: 2), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(online: true), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(match: "new"), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(.init(scope: scope(launchID: UUID()), lemmaIDs: [1, 2]), id: 1))
        XCTAssertFalse(request.admits(request, id: 3))
        XCTAssertFalse(request.admits(nil, id: 1))
    }

}

final class LocalChessDuelClockTests: XCTestCase {
    func testAlternatingMovesChargeOnlyActiveBankAndNeverReset() {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start, policy: .fortyFive)
        XCTAssertEqual(clock.remaining(.player, now: start), .seconds(45))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(10))), .seconds(45))
        XCTAssertFalse(clock.accept(.bot, now: start.advanced(by: .seconds(10))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(10))), .seconds(35))
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(10))))
        XCTAssertTrue(clock.accept(.bot, now: start.advanced(by: .seconds(22))))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(22))), .seconds(33))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(22))), .seconds(35))
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(37))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(37))), .seconds(20))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(37))), .seconds(33))
    }

    func testNewThirtySecondBankVectorAndLegacyPolicyCompatibility() {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start)
        XCTAssertEqual(clock.policy, .thirty)
        XCTAssertEqual(clock.remaining(.player, now: start), .seconds(30))
        XCTAssertEqual(clock.remaining(.bot, now: start), .seconds(30))
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .milliseconds(10_000))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .milliseconds(10_000))), .milliseconds(20_000))
        XCTAssertTrue(clock.accept(.bot, now: start.advanced(by: .milliseconds(20_000))))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .milliseconds(20_000))), .milliseconds(20_000))
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .milliseconds(39_999))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .milliseconds(39_999))), .milliseconds(1))
        XCTAssertNil(clock.expire(now: start.advanced(by: .milliseconds(59_998))))
        XCTAssertEqual(clock.expire(now: start.advanced(by: .milliseconds(59_999))), .bot)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "chess_30s"), 0)
        XCTAssertEqual(DuelChessClockPolicy(rawValue: "chess_45s")?.bankMs, 45_000)
        XCTAssertNil(DuelChessClockPolicy(rawValue: "per_turn_30s"))
    }

    func testSharedNinetySecondBankVector() {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start, policy: .fortyFive)
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .milliseconds(10_000))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .milliseconds(10_000))), .milliseconds(35_000))
        XCTAssertTrue(clock.accept(.bot, now: start.advanced(by: .milliseconds(30_000))))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .milliseconds(30_000))), .milliseconds(25_000))
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .milliseconds(64_999))))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .milliseconds(64_999))), .milliseconds(1))
        XCTAssertNil(clock.expire(now: start.advanced(by: .milliseconds(89_998))))
        XCTAssertEqual(clock.expire(now: start.advanced(by: .milliseconds(89_999))), .bot)
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .milliseconds(89_999))), .zero)
    }

    func testExactZeroIsTerminalAndBotThinkTimeCounts() {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start, policy: .fortyFive)
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(44))))
        XCTAssertNil(clock.expire(now: start.advanced(by: .milliseconds(88_999))))
        XCTAssertFalse(clock.accept(.bot, now: start.advanced(by: .seconds(89))))
        XCTAssertEqual(clock.loser, .bot)
        XCTAssertEqual(clock.active, nil)
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(100))), .zero)
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(100))), .seconds(1))
        XCTAssertFalse(clock.accept(.player, now: start.advanced(by: .seconds(100))))
        XCTAssertEqual(clock.expire(now: start.advanced(by: .seconds(100))), .bot)
    }

    func testFreshRoundAndTurnRejectStaleBotReceipt() {
        let start = ContinuousClock.now
        let first = LocalChessDuelClock(now: start, policy: .fortyFive), second = LocalChessDuelClock(now: start, policy: .fortyFive)
        let launch = UUID(), visit = UUID()
        let old = LocalChessTaskReceipt(launchID: launch, visit: visit, round: 1, turnSeq: 2, clockID: first.id, side: .bot)
        XCTAssertNotEqual(old, LocalChessTaskReceipt(launchID: launch, visit: visit, round: 2, turnSeq: 2, clockID: second.id, side: .bot))
        XCTAssertNotEqual(old, LocalChessTaskReceipt(launchID: launch, visit: visit, round: 1, turnSeq: 3, clockID: first.id, side: .player))
        XCTAssertNotEqual(old, LocalChessTaskReceipt(launchID: launch, visit: UUID(), round: 1, turnSeq: 2, clockID: first.id, side: .bot))
        let firstInput = LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 3, deadline: 0,
                                              clockID: first.id, clockVisit: visit)
        let reopenedInput = LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 3, deadline: 0,
                                                 clockID: first.id, clockVisit: UUID())
        XCTAssertNotEqual(firstInput, reopenedInput, "A prior visit cannot submit into the same running clock")
        XCTAssertNotEqual(firstInput, LocalDuelTurnReceipt(round: 1, turnSeq: 3, lives: 3, deadline: 0,
                                                           clockID: first.id, clockVisit: nil))
        XCTAssertEqual(LocalChessDuelClock.displaySeconds(.milliseconds(1)), 1)
        XCTAssertEqual(LocalChessDuelClock.displaySeconds(.zero), 0)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "chess_45s", matchFormat: "three_lives"), 0)
        XCTAssertEqual(DuelWordEngine.turnDurationSeconds(forTimerPolicy: "per_turn_30s", matchFormat: "three_lives"), 35)
    }
}

extension DuelWordEngineTests {
    func testHeldWordV2RequestUsesOnlyCanonicalWord() throws {
        let engine = try loadEngine()
        func request(_ input: String, protocolName: String = DuelWordV2Wire.protocolName,
                     version: String? = nil, used: Set<Int64> = [], revoked: Set<String>? = []) -> [String: Any]? {
            DuelWordV2Wire.request(engine: engine, negotiatedProtocol: protocolName,
                language: "en", lexiconVersion: version ?? engine.lexiconVersion,
                matchId: "test-match", generation: "b1412f25-938d-4a59-8b85-9472c73acabc",
                expectedTurnSeq: 0, opId: "operation", originalCommittedInput: input,
                requiredLetter: "a", usedLemmaIds: used, minLength: 2, revokedFormIds: revoked)
        }
        let body = try XCTUnwrap(request("Apple"))
        XCTAssertEqual(Set(body.keys), Set(["matchId", "generation", "expectedTurnSeq", "opId",
                                            "lexiconVersion", "wordProtocol", "word"]))
        XCTAssertEqual(body["word"] as? String, "apple")
        for input in [" Apple", "Apple ", "apple\n", "аpple", "apple0", String(repeating: "a", count: 65), "notawordxyz"] {
            XCTAssertNil(request(input))
        }
        XCTAssertNil(request("apple", protocolName: "legacy"))
        XCTAssertNil(request("apple", version: "wrong-version"))
        guard case .accepted(_, _, let apple, _, _, _, _, _) = engine.validateLocalMove(
            lang: "en", rawInput: "apple", requiredLetter: "a", usedLemmaIds: []) else {
            return XCTFail("Expected approved apple")
        }
        XCTAssertNil(request("Apple", used: [apple]))
        XCTAssertNil(request("Apple", revoked: nil))
        XCTAssertNil(request("Apple", revoked: ["en:w:\(apple)"]))
    }

    func testHeldWordV2ProjectionResolvesOnlyApprovedWordsAndCanonicalDuplicateIdentity() throws {
        let engine = try loadEngine()
        func projection(_ payload: [String: Any], used: Set<Int64> = [],
                        next: String = "s", revoked: Set<String>? = []) -> DuelValidationResult? {
            DuelWordV2Wire.verifyProjection(engine: engine, negotiatedProtocol: DuelWordV2Wire.protocolName,
                language: "en", lexiconVersion: engine.lexiconVersion,
                payload: payload, expectedGeneration: "b1412f25-938d-4a59-8b85-9472c73acabc",
                expectedRevision: 2, expectedSeq: 1, expectedMoverSlot: 1,
                requiredLetter: "b", claimedNextLetter: next,
                usedLemmaIds: used, minLength: 2, revokedFormIds: revoked)
        }
        let payload: [String: Any] = [
            "g": "b1412f25-938d-4a59-8b85-9472c73acabc", "r": 2, "s": 1,
            "p": 1, "ts": 100, "op": "op", "n": "s",
            "wordProtocol": DuelWordV2Wire.protocolName, "word": "books"
        ]
        guard case .accepted(let norm, _, let lemma, _, _, _, _, _)? = projection(payload) else {
            return XCTFail("Expected approved books")
        }
        XCTAssertEqual(norm, "books")
        guard case .accepted(_, _, let base, _, _, _, _, _) = engine.validateLocalMove(
            lang: "en", rawInput: "book", requiredLetter: "b", usedLemmaIds: []) else {
            return XCTFail("Expected approved book")
        }
        XCTAssertEqual(lemma, base)
        XCTAssertNil(projection(payload, used: [base]))
        XCTAssertNil(projection(payload, revoked: nil))
        XCTAssertNil(projection(payload, revoked: [engine.opaqueFormId(lang: "en", normWord: "books", lemmaEntryId: base, isInflectedForm: true)]))
        XCTAssertNil(projection(payload, next: "z"))
        for word in ["Books", "books ", "bоoks", "b00ks", "badunknownwordxyz"] {
            var bad = payload
            bad["word"] = word
            XCTAssertNil(projection(bad))
        }
        XCTAssertNil(projection(["word": "books"]))
        for (key, value) in [("r", 3 as Any), ("p", 2 as Any), ("s", 1.5 as Any), ("ts", true as Any), ("g", "wrong" as Any), ("op", "bad id" as Any)] {
            var malformed = payload
            malformed[key] = value
            XCTAssertNil(projection(malformed))
        }
        for key in ["formId", "lemmaEntryId", "submittedText", "displayWord", "canonicalWord", "f", "i", "wordId", "form_id", "lemma_entry_id", "submitted_text", "display_word", "canonical_word", "word_id"] {
            var mixed = payload
            mixed[key] = NSNull()
            XCTAssertNil(projection(mixed))
        }
    }

    func testLegacyDecoderRejectsExplicitWordProtocolInsteadOfDowngrading() {
        XCTAssertNotNil(SupabaseSyncClient.parseMatchDict(["id": "legacy", "l": "en"]))
        for value in [DuelWordV2Wire.protocolName, "unknown", NSNull()] as [Any] {
            XCTAssertNil(SupabaseSyncClient.parseMatchDict(["id": "legacy", "l": "en", "wp": value]))
            XCTAssertNil(SupabaseSyncClient.parseMatchDict(["id": "legacy", "l": "en", "wordProtocol": value]))
            XCTAssertNil(SupabaseSyncClient.parseMatchDict(["id": "legacy", "l": "en", "word": value]))
        }
        let legacy = SupabaseSyncClient.parseMatchDict(["id": "legacy", "l": "en", "p1": "a"])!
        let old: [String: Any] = ["s": 1, "i": 17, "p": 1, "f": "en:w:17", "n": "e"]
        XCTAssertNotNil(SupabaseSyncClient.parseCompactLastMove(match: legacy, last: old))
        for key in ["wordProtocol", "word", "wp"] {
            var mixed = old
            mixed[key] = NSNull()
            XCTAssertNil(SupabaseSyncClient.parseCompactLastMove(match: legacy, last: mixed))
        }
    }
    func testLegacyDuelEnvelopeAndRowsRejectAllExplicitWordMarkers() {
        let row: [String: Any] = ["id": "one", "turn_seq": 1, "player_id": "p1",
            "submitted_text": "book", "canonical_word": "book", "lemma_entry_id": 2, "next_letter": "k"]
        XCTAssertNotNil(SupabaseSyncClient.parseLegacyMoveDict(row))
        let envelope: [String: Any] = ["outcome": "ACCEPTED", "header": ["id": "room"],
                                       "last": ["s": 1, "f": "en:w:2"], "move": row]
        XCTAssertTrue(SupabaseSyncClient.allowsLegacyDuelEnvelope(envelope))
        for marker in ["wp", "wordProtocol", "word"] {
            for value in [NSNull(), "en-word-v2"] as [Any] {
                var badRow = row
                badRow[marker] = value
                XCTAssertNil(SupabaseSyncClient.parseLegacyMoveDict(badRow))
                var badEnvelope = envelope
                badEnvelope[marker] = value
                XCTAssertFalse(SupabaseSyncClient.allowsLegacyDuelEnvelope(badEnvelope))
                for nested in ["header", "match", "last", "move"] {
                    var nestedEnvelope = envelope
                    nestedEnvelope[nested] = badRow
                    XCTAssertFalse(SupabaseSyncClient.allowsLegacyDuelEnvelope(nestedEnvelope))
                }
            }
        }
    }

    func testHeldWordV2RejectsAmbiguousPackageWithoutChangingLegacyEngine() throws {
        let duplicated: [String: Any] = [
            "lexicon_version": "fixture",
            "words": ["en": [
                [1, "apple", "a", "e", 10, "n"] as [Any],
                [2, "apple", "a", "e", 10, "n"] as [Any]
            ]]
        ]
        let engine = try DuelWordEngine(data: JSONSerialization.data(withJSONObject: duplicated))
        XCTAssertFalse(engine.wordV2PackageUnambiguous)
        XCTAssertNil(DuelWordV2Wire.request(engine: engine,
            negotiatedProtocol: DuelWordV2Wire.protocolName, language: "en", lexiconVersion: "fixture",
            matchId: "match", generation: "b1412f25-938d-4a59-8b85-9472c73acabc",
            expectedTurnSeq: 0, opId: "operation", originalCommittedInput: "apple",
            requiredLetter: "a", usedLemmaIds: [], minLength: 2, revokedFormIds: []))
    }

    func testHeldWordV2RejectsLocalOnlyNegativeLemma() throws {
        let fixture: [String: Any] = [
            "lexicon_version": "fixture",
            "words": ["en": [[-1, "apple", "a", "e", 10, "n"] as [Any]]]
        ]
        let engine = try DuelWordEngine(data: JSONSerialization.data(withJSONObject: fixture))
        XCTAssertNil(DuelWordV2Wire.request(engine: engine,
            negotiatedProtocol: DuelWordV2Wire.protocolName, language: "en", lexiconVersion: "fixture",
            matchId: "match", generation: "b1412f25-938d-4a59-8b85-9472c73acabc",
            expectedTurnSeq: 0, opId: "operation", originalCommittedInput: "apple",
            requiredLetter: "a", usedLemmaIds: [], minLength: 2, revokedFormIds: []))
    }

    func testHeldWordV2PinsNextWithoutOfflineFallbackAndRequiresExactMetadata() throws {
        let fixture: [String: Any] = [
            "lexicon_version": "fixture",
            "words": ["en": [
                [1, "apple", "a", "e", 10, "n"] as [Any],
                [2, "book", "b", "k", 10, "n"] as [Any]
            ]],
            "inflections": ["en": [["books", 2, "s"] as [Any]]]
        ]
        let engine = try DuelWordEngine(data: JSONSerialization.data(withJSONObject: fixture))
        let accepted = engine.validatePinnedWordV2(word: "apple", requiredLetter: "a",
            usedLemmaIds: [], minLength: 2, topicFilter: "", revokedFormIds: [])
        guard case .accepted(_, _, _, let next, _, _, _, let fallback)? = accepted else {
            return XCTFail("Expected authoritative exact next letter")
        }
        XCTAssertEqual(next, "e")
        XCTAssertFalse(fallback)
        XCTAssertNil(engine.validatePinnedWordV2(word: "apple", requiredLetter: "a",
            usedLemmaIds: [], minLength: 1, topicFilter: "", revokedFormIds: []))
        XCTAssertNil(engine.validatePinnedWordV2(word: "apple", requiredLetter: "a",
            usedLemmaIds: [], minLength: 32, topicFilter: "", revokedFormIds: []))
        let form = engine.validatePinnedWordV2(word: "books", requiredLetter: "b",
            usedLemmaIds: [], minLength: 2, topicFilter: "", revokedFormIds: ["en:w:2"])
        XCTAssertNotNil(form, "Exact form revocation must not invent a lemma-wide policy")
        XCTAssertNil(engine.validatePinnedWordV2(word: "books", requiredLetter: "b",
            usedLemmaIds: [], minLength: 2, topicFilter: "", revokedFormIds: ["en:i:2:0"]))
        XCTAssertNil(engine.validatePinnedWordV2(word: "books", requiredLetter: "", usedLemmaIds: [],
            minLength: 2, topicFilter: "", revokedFormIds: []))

        func request(match: String = "m:1", op: String = "op.1", seq: Int = 0,
                     generation: String = "b1412f25-938d-4a59-8b85-9472c73acabc") -> [String: Any]? {
            DuelWordV2Wire.request(engine: engine, negotiatedProtocol: DuelWordV2Wire.protocolName,
                language: "en", lexiconVersion: "fixture", matchId: match, generation: generation,
                expectedTurnSeq: seq, opId: op, originalCommittedInput: "Apple", requiredLetter: "a",
                usedLemmaIds: [], minLength: 2, revokedFormIds: [])
        }
        XCTAssertNotNil(request(seq: 65_536))
        XCTAssertNil(request(seq: 65_537))
        XCTAssertNil(request(match: "m.1"))
        XCTAssertNil(request(op: "hello world"))
        XCTAssertNil(request(generation: "b1412f25-938d-1a59-8b85-9472c73acabc"))
    }

}

extension DuelWordEngineTests {
    func testBotProposalUsesValidatedFieldsAndRejectsWrongIdentityOrTurn() throws {
        let engine = try loadEngine()
        let result = engine.validateLocalMove(lang: "en", rawInput: "apple",
            requiredLetter: "a", usedLemmaIds: [], minLength: 3, nextMinLength: 2)
        guard case .accepted(let norm, let display, let id, let next, _, _, _, _) = result else {
            return XCTFail("Expected fixture apple")
        }
        func proposal(_ lemma: Int64? = nil, word: String = "apple") -> DuelLexiconEntry {
            .init(id: lemma ?? id, norm: word, start: "a", next: "z", frequency: 0,
                pos: "", topic: "", examTag: "", display: "untrusted display")
        }
        func admission(_ entry: DuelLexiconEntry, exhausted: Bool = false,
                       required: String = "a", used: Set<Int64> = [],
                       minimum: Int = 3) -> LocalBotValidatedMove? {
            LocalBotValidatedMove.admit(engine: engine, proposal: entry, exhausted: exhausted,
                lang: "en", requiredLetter: required, usedLemmaIDs: used,
                minLength: minimum, nextMinLength: 2, topicFilter: "")
        }
        let accepted = try XCTUnwrap(admission(proposal()))
        XCTAssertEqual(accepted.normWord, norm)
        XCTAssertEqual(accepted.displayWord, display)
        XCTAssertEqual(accepted.startLetter, "a")
        XCTAssertEqual(accepted.nextLetter, next)
        XCTAssertEqual(accepted.lemmaEntryID, id)
        XCTAssertNil(admission(proposal(id == 0 ? 1 : 0)))
        XCTAssertNil(admission(proposal(), exhausted: true))
        XCTAssertNil(admission(proposal(), required: "z"))
        XCTAssertNil(admission(proposal(), used: [id]))
        XCTAssertNil(admission(proposal(), minimum: 6))
        XCTAssertNil(admission(proposal(word: "aрple"))) // non-ASCII p
    }
}

extension LocalChessDuelClockTests {
    func testBotHesitationKeepsExistingTurnAndExhaustionWaitsForActualZero() {
        XCTAssertEqual(LocalBotNoReplyDisposition.resolve(usesChessClock: true, exhausted: false),
            .retrySameChessTurn)
        XCTAssertEqual(LocalBotNoReplyDisposition.resolve(usesChessClock: true, exhausted: true),
            .awaitChessExpiry)
        XCTAssertEqual(LocalBotNoReplyDisposition.resolve(usesChessClock: false, exhausted: false),
            .legacyOutcome)
        XCTAssertEqual(LocalBotNoReplyDisposition.resolve(usesChessClock: false, exhausted: true),
            .legacyOutcome)
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start)
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(5))))
        let sameClock = clock.id
        for elapsed in [11, 16, 23] {
            XCTAssertNil(clock.expire(now: start.advanced(by: .seconds(elapsed))))
            XCTAssertEqual(clock.active, .bot)
            XCTAssertEqual(clock.id, sameClock)
            XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(elapsed))),
                .seconds(Int64(35 - elapsed)))
        }
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(34))), .seconds(25))
        XCTAssertNil(clock.expire(now: start.advanced(by: .milliseconds(34_999))))
        XCTAssertEqual(clock.expire(now: start.advanced(by: .seconds(35))), .bot)
    }

    func testLocalChessReceiptRequiresForegroundOwnerAndFreshVisitWithoutRefill() throws {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start)
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(5))))
        let launch = UUID(), oldVisit = UUID(), newVisit = UUID()
        func receipt(visit: UUID?, foreground: Bool, owner: Bool = true,
                     startedRound: Int? = 1, ongoing: Bool = true) -> LocalChessTaskReceipt? {
            LocalChessTaskReceipt.admitted(launchID: launch, visit: visit, round: 1,
                startedRound: startedRound, turnSeq: 2, clock: clock, ongoing: ongoing,
                foreground: foreground, ownerCurrent: owner)
        }
        let old = try XCTUnwrap(receipt(visit: oldVisit, foreground: true))
        XCTAssertNil(receipt(visit: oldVisit, foreground: false))
        XCTAssertNil(receipt(visit: nil, foreground: true))
        XCTAssertNil(receipt(visit: newVisit, foreground: true, owner: false))
        XCTAssertNil(receipt(visit: newVisit, foreground: true, startedRound: 0))
        XCTAssertNil(receipt(visit: newVisit, foreground: true, ongoing: false))
        let resumed = try XCTUnwrap(receipt(visit: newVisit, foreground: true))
        XCTAssertNotEqual(old, resumed)
        XCTAssertEqual(old.clockID, resumed.clockID)
        XCTAssertEqual(resumed.side, .bot)
        XCTAssertTrue(old.allowsBotPlanning(exhaustedClockID: nil))
        XCTAssertFalse(old.allowsBotPlanning(exhaustedClockID: clock.id))
        XCTAssertFalse(resumed.allowsBotPlanning(exhaustedClockID: clock.id))
        XCTAssertTrue(resumed.allowsBotPlanning(exhaustedClockID: UUID()))
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(19))), .seconds(16))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(19))), .seconds(25))
        XCTAssertEqual(clock.expire(now: start.advanced(by: .seconds(35))), .bot)
        XCTAssertNil(receipt(visit: newVisit, foreground: true))
    }

    func testMalformedBotNeutralStopDoesNotSwitchOrRefillBank() {
        let start = ContinuousClock.now
        var clock = LocalChessDuelClock(now: start)
        XCTAssertTrue(clock.accept(.player, now: start.advanced(by: .seconds(5))))
        clock.stopUnavailable(now: start.advanced(by: .seconds(12)))
        XCTAssertNil(clock.active)
        XCTAssertNil(clock.loser)
        XCTAssertEqual(clock.remaining(.bot, now: start.advanced(by: .seconds(100))), .seconds(23))
        XCTAssertEqual(clock.remaining(.player, now: start.advanced(by: .seconds(100))), .seconds(25))
        XCTAssertFalse(clock.accept(.bot, now: start.advanced(by: .seconds(13))))
        XCTAssertNil(clock.expire(now: start.advanced(by: .seconds(100))))
    }
}

extension LocalChessDuelClockTests {
    func testPracticeLaunchAndClockReceiptRequirePositiveOriginalLocalOwner() {
        let settings = NSObject(), context = NSObject(), container = NSObject()
        let originalActivation = UUID(), visit = UUID(), launch = UUID()
        func owner(profile: String = "local-profile", activation: UUID? = nil,
                   createdAtMs: Int64 = 1, kind: ProfileKind = .adult) -> WordGameMountedOwner {
            .init(settingsID: ObjectIdentifier(settings), profileID: profile,
                createdAtMs: createdAtMs, kind: kind, activation: activation ?? originalActivation,
                contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        }
        let original = owner()
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: nil, observedOwner: nil))
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: nil, observedOwner: original))
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: original, observedOwner: nil))
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: original, observedOwner: owner(profile: "other")))
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: original, observedOwner: owner(activation: UUID())))
        XCTAssertFalse(LocalDuelOwnerAdmission.matches(launchingOwner: original, observedOwner: owner(createdAtMs: 2)))
        XCTAssertTrue(LocalDuelOwnerAdmission.matches(launchingOwner: original, observedOwner: original))
        XCTAssertTrue(LocalDuelOwnerAdmission.canIssue(renderedOwner: original, observedOwner: original,
            renderedVisit: visit, observedVisit: visit))
        let exactVisit = LocalDuelPracticeVisit(owner: original)
        XCTAssertTrue(exactVisit.admits(observedOwner: original))
        XCTAssertFalse(exactVisit.admits(observedOwner: nil))
        XCTAssertFalse(exactVisit.admits(observedOwner: owner(activation: UUID())))
        let anotherLocalOwner = owner(kind: .child)
        XCTAssertFalse(exactVisit.admits(observedOwner: anotherLocalOwner))
        XCTAssertTrue(LocalDuelOwnerAdmission.canIssue(renderedOwner: anotherLocalOwner, observedOwner: anotherLocalOwner,
            renderedVisit: visit, observedVisit: visit))
        XCTAssertFalse(LocalDuelOwnerAdmission.canIssue(renderedOwner: original, observedOwner: original,
            renderedVisit: nil, observedVisit: nil))
        XCTAssertFalse(LocalDuelOwnerAdmission.canIssue(renderedOwner: original, observedOwner: original,
            renderedVisit: visit, observedVisit: UUID()))
        XCTAssertFalse(LocalDuelOwnerAdmission.canIssue(renderedOwner: original, observedOwner: owner(activation: UUID()),
            renderedVisit: visit, observedVisit: visit))
        let clock = LocalChessDuelClock(now: ContinuousClock.now)
        func receipt(launching: WordGameMountedOwner?, observed: WordGameMountedOwner?) -> LocalChessTaskReceipt? {
            LocalChessTaskReceipt.admitted(launchID: launch, visit: visit, round: 0,
                startedRound: 0, turnSeq: 1, clock: clock, ongoing: true, foreground: true,
                ownerCurrent: LocalDuelOwnerAdmission.matches(launchingOwner: launching, observedOwner: observed))
        }
        XCTAssertNil(receipt(launching: nil, observed: nil))
        XCTAssertNil(receipt(launching: nil, observed: original))
        XCTAssertNil(receipt(launching: original, observed: nil))
        XCTAssertNil(receipt(launching: original, observed: owner(activation: UUID())))
        XCTAssertNotNil(receipt(launching: original, observed: original))
    }
}

extension DuelWordEngineTests {
    func testUsedDuelWordsSearchPreservesRawBudgetAndOrdinaryFiltering() {
        let moves = [
            BoardChainMove(turnSeq: 1, isMine: false, playerLabel: "Bot",
                displayWord: "Apple", normWord: "apple", startLetter: "a",
                nextLetter: "e", lemmaEntryId: 1),
            BoardChainMove(turnSeq: 2, isMine: true, playerLabel: "You",
                displayWord: "Eagle", normWord: "eagle", startLetter: "e",
                nextLetter: "e", lemmaEntryId: 2)
        ]
        func search(_ raw: String, letter: String = "ALL") -> [Int]? {
            UsedDuelWordsSearch.filtered(moves, rawSearch: raw, selectedLetter: letter)?.map(\.turnSeq)
        }
        XCTAssertEqual(search("  APP  "), [1])
        XCTAssertEqual(search("eAg", letter: "E"), [2])
        XCTAssertEqual(search("eAg", letter: "A"), [])
        XCTAssertEqual(search("   "), [1, 2])
        XCTAssertEqual(search("   ", letter: "A"), [1])
        let edge = String(repeating: "a", count: 4_000)
        XCTAssertEqual(search(edge), [])
        let multi = String(repeating: "ӯ", count: 2_000)
        XCTAssertEqual(search(multi), [])
        for invalid in [edge + " ", multi + " ", String(repeating: " ", count: 4_001)] {
            XCTAssertNil(search(invalid), "Raw oversize is unavailable, even if trimming would fit")
            XCTAssertNil(search(invalid, letter: "A"))
            XCTAssertEqual(UsedDuelWordsSearch.clearedOversized(invalid), "")
        }
        XCTAssertNil(UsedDuelWordsSearch.clearedOversized(edge))
        XCTAssertNil(UsedDuelWordsSearch.clearedOversized("  apple  "),
            "An old clear action cannot erase the now-valid current draft")
        XCTAssertEqual(search("  apple  "), [1], "Editing back within the budget restores normal results")
    }
}
