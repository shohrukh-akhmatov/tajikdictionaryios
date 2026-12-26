import XCTest
@testable import TajikDictionary

final class EntryDetailRelatedPreviewTests: XCTestCase {
    func testPreviewRequiresTranslationReveal() {
        XCTAssertNil(EntryDetailRelatedPreview.text("тарҷума", translationsVisible: false))
        XCTAssertEqual(EntryDetailRelatedPreview.text("  тарҷума  ", translationsVisible: true), "тарҷума")
    }

    func testMissingPreviewDoesNotCreateFallback() {
        XCTAssertNil(EntryDetailRelatedPreview.text("", translationsVisible: true))
        XCTAssertNil(EntryDetailRelatedPreview.text(" \n\t ", translationsVisible: true))
        XCTAssertEqual(EntryDetailRelatedPreview.text("one, two", translationsVisible: true), "one, two")
    }

    func testGeneralHintsUseOnlySelectedLanguageAndOnlyWithoutOrdinaryTranslation() {
        func sense(_ id: Int64, tg: String?, ru: String?) -> LexicalSense {
            var glosses: [String: SenseGloss] = [:]
            if let tg { glosses["tg"] = SenseGloss(gloss: tg, usageNote: nil) }
            if let ru { glosses["ru"] = SenseGloss(gloss: ru, usageNote: nil) }
            return LexicalSense(id: id, order: Int(id), pos: nil, register: nil, domain: nil,
                cefrLevel: nil, defEn: nil, grammarPattern: nil, glosses: glosses, examples: [])
        }
        let senses = [
            sense(1, tg: "first", ru: "different"),
            sense(2, tg: "first", ru: nil),
            sense(3, tg: "second", ru: "different"),
            sense(4, tg: " ", ru: "another"),
        ]
        XCTAssertEqual(EntryDetailRelatedPreview.generalHints(senses: senses, target: .tajik,
            hasSelectedTranslations: false), ["first", "second"])
        XCTAssertEqual(EntryDetailRelatedPreview.generalHints(senses: senses, target: .russian,
            hasSelectedTranslations: false), ["different", "another"])
        XCTAssertTrue(EntryDetailRelatedPreview.generalHints(senses: senses, target: .uzbek,
            hasSelectedTranslations: false).isEmpty)
        XCTAssertTrue(EntryDetailRelatedPreview.generalHints(senses: senses, target: .tajik,
            hasSelectedTranslations: true).isEmpty)
    }
    func testSelectedTranslationsNeverFallsBackToOtherLanguages() {
        let en = Translation(entryId: 1, language: .english, headword: "word", pos: nil, note: nil, position: 1)
        let enFirst = Translation(entryId: 2, language: .english, headword: "term", pos: nil, note: nil, position: 0)
        let uz = Translation(entryId: 3, language: .uzbek, headword: "soʻz", pos: nil, note: nil, position: 0)
        let grouped: [Language: [Translation]] = [.english: [en, uz, enFirst], .uzbek: [uz]]
        XCTAssertEqual(EntryDetailRelatedPreview.selectedTranslations(grouped, target: .english).map(\.entryId), [2, 1])
        XCTAssertEqual(EntryDetailRelatedPreview.selectedTranslations(grouped, target: .uzbek).map(\.entryId), [3])
        XCTAssertTrue(EntryDetailRelatedPreview.selectedTranslations(grouped, target: .tajik).isEmpty)
    }
}
