import XCTest
@testable import TajikDictionary

final class WordGameClozeChoiceTests: XCTestCase {
    private func card(_ id: Int64, preview: String, cloze: String? = nil,
                      accepted: [String] = [], language: Language = .tajik) -> WordCardCandidate {
        .init(entryId: id, language: language, headword: "word\(id)", preview: preview,
              pos: nil, frequency: 1, topic: nil, exampleTg: nil, examplePartner: nil,
              clozeEn: cloze, clozeAcceptedEn: accepted)
    }

    private func round(_ target: WordCardCandidate, other: [WordCardCandidate] = [],
                       fallback: [String] = [], mode: DictionaryMode = .tjEn) throws -> GameRoundItem {
        try XCTUnwrap(WordGameEngine.makeRoundItems(selected: [target], allPool: [target] + other,
            fallbackDistractors: fallback, progressById: [:], studyMode: mode).first)
    }

    private func assertClozeChoiceContract(_ item: GameRoundItem, target: String,
                                           file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(item.targetAnswer, target, file: file, line: line)
        XCTAssertEqual(item.buildTarget, target, file: file, line: line)
        XCTAssertEqual(item.clozePrompt?.target, target, file: file, line: line)
        XCTAssertEqual(item.choices.filter { $0.caseInsensitiveCompare(target) == .orderedSame }.count,
                       1, file: file, line: line)
        for distractor in item.choices where distractor.caseInsensitiveCompare(target) != .orderedSame {
            XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: distractor, target: item.buildTarget,
                acceptedAnswers: item.acceptedAnswers), .wrong, file: file, line: line)
        }
        XCTAssertEqual(Array(item.tiles.joined()).sorted(), Array(target).sorted(), file: file, line: line)
    }

    func testInflectedClozeUsesSentenceTargetAndRejectsAcceptedAliasDistractors() throws {
        let item = try round(card(1, preview: "to go, move", cloze: "Yesterday I {{went}} home.",
            accepted: ["travelled", "to stroll", "we  left"]),
            other: [card(2, preview: "WENT"), card(3, preview: "travelled"), card(4, preview: "stroll"),
                    card(5, preview: "travlled"), card(6, preview: "move")],
            fallback: ["we left", "walk", "stay", "arrive"])
        assertClozeChoiceContract(item, target: "went")
        XCTAssertTrue(item.hasUsableMultipleChoices)
        XCTAssertEqual(item.challengeKind, .typing)
        XCTAssertEqual(item.clozeSentence, "Yesterday I ____ home.")
        XCTAssertTrue(item.acceptedAnswers.contains("travelled"))
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "stroll", target: item.buildTarget,
            acceptedAnswers: item.acceptedAnswers), .exact)
    }

    func testMultiwordClozeTilesAndDistractorsFollowActualPhrase() throws {
        let item = try round(card(1, preview: "to care", cloze: "She {{looked after}} him.",
            accepted: ["cared for"]),
            other: [card(2, preview: "looked  after"), card(3, preview: "cared for"),
                    card(4, preview: "looked at"), card(5, preview: "saw"),
                    card(6, preview: "went away"), card(7, preview: "found him")])
        assertClozeChoiceContract(item, target: "looked after")
        XCTAssertTrue(item.hasUsableMultipleChoices)
        XCTAssertTrue(item.isCollocation)
        XCTAssertTrue(item.choices.allSatisfy { $0.split(whereSeparator: { $0.isWhitespace }).count > 1 })
    }

    func testInsufficientDistinctAlternativesKeepTypingUsable() throws {
        // All built-in English fallback choices deliberately overlap the
        // synthetic accepted variants; no unrelated fixture data is loaded.
        let accepted = ["water", "house", "book", "time", "school", "friend"]
        let item = try round(card(1, preview: "to walk", cloze: "He {{walked}} home.", accepted: accepted))
        assertClozeChoiceContract(item, target: "walked")
        XCTAssertEqual(item.choices, ["walked"])
        XCTAssertFalse(item.hasUsableMultipleChoices)
        XCTAssertEqual(item.challengeKind, .typing)
        XCTAssertEqual(WordGameEngine.checkTypedAnswer(input: "walked", target: item.buildTarget,
            acceptedAnswers: item.acceptedAnswers), .exact)
    }

    func testOrdinaryDictionaryCardRetainsPrimaryAndBareBuilder() throws {
        let item = try round(card(1, preview: "to go, move"),
            other: [card(2, preview: "move"), card(3, preview: "wait")])
        XCTAssertNil(item.clozePrompt)
        XCTAssertEqual(item.targetAnswer, "to go")
        XCTAssertEqual(item.buildTarget, "go")
        XCTAssertEqual(item.choices.filter { $0 == "to go" }.count, 1)
        XCTAssertFalse(item.choices.contains("move"))
        XCTAssertFalse(item.choices.contains("go"))
        XCTAssertEqual(Array(item.tiles.joined()).sorted(), Array("go").sorted())
    }

    func testNoForeignBuiltInsForTajikOrUzbekTarget() throws {
        let tajik = try round(card(1, preview: "калима", language: .russian), mode: .tjRu)
        XCTAssertEqual(tajik.choices, ["калима"])
        XCTAssertFalse(tajik.hasUsableMultipleChoices)
        let uzbek = try round(card(2, preview: "kitob", language: .english), mode: .uzEn)
        XCTAssertEqual(uzbek.choices, ["kitob"])
        XCTAssertFalse(uzbek.hasUsableMultipleChoices)
    }

    func testStrictChoiceAdmissionRejectsMalformedAndAmbiguousChoices() {
        func admitted(_ choices: [String], target: String = "walked", accepted: [String] = ["strolled"]) -> Bool {
            WordGameEngine.hasUsableMultipleChoices(choices, target: target, acceptedAnswers: accepted)
        }
        XCTAssertTrue(admitted(["walked", "book", "time"]))
        XCTAssertFalse(admitted(["walked", "book"]))
        XCTAssertFalse(admitted(["walked", "book", "time", "school", "friend"]))
        XCTAssertFalse(admitted(["walked", "book", "BOOK"]))
        XCTAssertFalse(admitted(["walked", "WALKED", "book", "time"]))
        XCTAssertFalse(admitted(["book", "time", "water"]))
        XCTAssertFalse(admitted(["walked", "strolled", "book"]))
        XCTAssertFalse(admitted(["walked", "walkd", "book"]))
        XCTAssertFalse(admitted(["walked", "bоok", "time"])) // Cyrillic o in Latin word
        XCTAssertFalse(admitted(["walked", "123", "time"]))
        XCTAssertFalse(admitted(["walked", "книга", "time"]))
        XCTAssertFalse(admitted(["walked", "漢字", "time"]))
        XCTAssertFalse(admitted(["walked", "went away", "time"]))
        XCTAssertFalse(admitted(["looked after", "went away", "went  away"],
            target: "looked after", accepted: []))
        XCTAssertFalse(admitted(["книга", "123", "дом"], target: "книга", accepted: []))
        XCTAssertFalse(admitted(["книга", "book", "дом"], target: "книга", accepted: []))
        XCTAssertTrue(admitted(["книга", "дом", "вода"], target: "книга", accepted: []))
        XCTAssertTrue(admitted(["oʻqish", "kitob", "maktab"], target: "oʻqish", accepted: []))
    }

    func testOrdinaryChoicesAlsoExcludeWrongShapeAndGraderAlternatives() throws {
        let item = try round(card(1, preview: "house, home"),
            other: [card(2, preview: "home"), card(3, preview: "houses"), card(4, preview: "hоuse"),
                    card(5, preview: "after work"), card(6, preview: "book"), card(7, preview: "water")])
        XCTAssertTrue(item.hasUsableMultipleChoices)
        XCTAssertFalse(item.choices.contains("home"))
        XCTAssertFalse(item.choices.contains("houses"))
        XCTAssertFalse(item.choices.contains("hоuse"))
        XCTAssertFalse(item.choices.contains("after work"))
        XCTAssertEqual(item.targetAnswer, "house")
        XCTAssertEqual(item.buildTarget, "house")
    }

    func testClozeUsesSelectedTemplateLanguageAndRejectsMixedDirectionPool() throws {
        let reverse = card(1, preview: "рафтан", cloze: "He {{walked}} home.", language: .english)
        let item = try round(reverse, other: [card(2, preview: "китоб", language: .english)],
                             fallback: ["китоб", "foreign option"], mode: .tjEn)
        assertClozeChoiceContract(item, target: "walked")
        XCTAssertTrue(item.hasUsableMultipleChoices)
        XCTAssertFalse(item.choices.contains("китоб"))
        XCTAssertFalse(item.choices.contains("foreign option"))
        XCTAssertTrue(item.choices.contains("house"))

        // Dictionary rows without a real translation should remain typing,
        // not invent an MCQ from the source headword and an unrelated language.
        let missing = try round(card(3, preview: ""))
        XCTAssertFalse(missing.hasUsableMultipleChoices)
    }

    func testBlankTargetPreviewCannotProduceSourceHeadwordDistractor() throws {
        let blank = card(2, preview: "")
        let item = try round(card(1, preview: "house"), other: [blank,
            card(3, preview: "book"), card(4, preview: "water")])
        XCTAssertTrue(item.hasUsableMultipleChoices)
        XCTAssertFalse(item.choices.contains(blank.headword))
        XCTAssertEqual(item.targetAnswer, "house")
    }
}
