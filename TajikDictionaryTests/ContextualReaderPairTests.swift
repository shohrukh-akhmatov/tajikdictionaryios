import Foundation
import XCTest
@testable import TajikDictionary

final class ContextualReaderPairTests: XCTestCase {
    func testInflectionPreservesSourceLanguageAndAmbiguityChecks() {
        let verb = SearchResult(id: 1, language: .english, headword: "to try", pos: .verb, preview: "urinmoq")
        let adjective = SearchResult(id: 2, language: .english, headword: "tried", pos: .adjective, preview: "sinalgan")
        let other = SearchResult(id: 3, language: .uzbek, headword: "tried", pos: nil, preview: "fixture")
        let outcome = SearchOutcome(query: "tried", results: [verb, adjective, other],
                                    searchedLanguages: [.english, .uzbek], suggestedMode: nil,
                                    inflectedVerbID: verb.id)
        XCTAssertNil(ReaderPairLookup.hit(outcome, mode: .uzEn))
        XCTAssertEqual(ReaderPairLookup.hit(outcome, mode: .uzEn, sourceLanguage: .english), verb)
        XCTAssertEqual(ReaderPairLookup.hit(outcome, mode: .uzEn, sourceLanguage: .uzbek), other)
    }

    @MainActor
    func testReaderFollowsLearningPairNotIndependentDictionaryPair() throws {
        let defaultsName = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let settings = SettingsStore(defaults: defaults)
        settings.mode = .uzEn
        settings.studyMode = .tjEn
        XCTAssertEqual(ReaderPairSelection.displayed(studyMode: settings.studyMode, localMode: nil), .tjEn)
        XCTAssertEqual(ReaderPairSelection.initial(surface: .dictionary, dictionaryMode: settings.mode,
                                                   studyMode: settings.studyMode), .uzEn)
        XCTAssertEqual(ReaderPairSelection.initial(surface: .study, dictionaryMode: settings.mode,
                                                   studyMode: settings.studyMode), .tjEn)
        XCTAssertEqual(ReaderPairSelection.displayed(studyMode: settings.studyMode, initialMode: .uzEn,
                                                     localMode: nil), .uzEn)
        XCTAssertEqual(ReaderPairSelection.displayed(studyMode: settings.studyMode, initialMode: .uzEn,
                                                     localMode: .tjRu), .tjRu)
        for mode in DictionaryMode.allCases {
            settings.studyMode = mode
            XCTAssertEqual(ReaderPairSelection.displayed(studyMode: settings.studyMode, localMode: nil), mode)
            XCTAssertEqual(ReaderPairSelection.displayed(studyMode: settings.studyMode, localMode: .ruEn), .ruEn)
            XCTAssertEqual(settings.studyMode, mode)
            XCTAssertEqual(settings.mode, .uzEn)
        }
    }

    func testRootReaderMountNeverAdoptsReplacementOwnerOrDictionaryActivation() {
        let settings = NSObject(), context = NSObject(), container = NSObject(), replacementContext = NSObject()
        let owner = WordGameMountedOwner(settingsID: ObjectIdentifier(settings),
            profileID: "A", createdAtMs: 1, kind: .adult, activation: UUID(),
            contextID: ObjectIdentifier(context), containerID: ObjectIdentifier(container))
        let receipt = WordGameLaunchOrigin(owner: owner, practiceSessionID: UUID(), mode: .tjEn)
        let activation = UUID()
        func mount(_ expected: WordGameLaunchOrigin?, _ observed: WordGameLaunchOrigin?,
                   _ initialMode: DictionaryMode? = .uzEn, _ expectedActivation: UUID? = activation,
                   _ observedMode: DictionaryMode = .uzEn, _ observedActivation: UUID = activation) -> WordGameLaunchOrigin? {
            ReaderMountAdmission.owner(expected: expected, observed: observed, initialMode: initialMode,
                expectedDictionaryActivation: expectedActivation, observedDictionaryMode: observedMode,
                observedDictionaryActivation: observedActivation)
        }
        XCTAssertEqual(mount(receipt, receipt), receipt)
        let replacement = WordGameMountedOwner(settingsID: owner.settingsID,
            profileID: owner.profileID, createdAtMs: owner.createdAtMs, kind: owner.kind, activation: UUID(),
            contextID: ObjectIdentifier(replacementContext), containerID: owner.containerID)
        let rebound = WordGameLaunchOrigin(owner: replacement, practiceSessionID: receipt.practiceSessionID, mode: receipt.mode)
        XCTAssertNil(mount(receipt, rebound))
        XCTAssertNil(mount(receipt, nil))
        XCTAssertNil(mount(receipt, WordGameLaunchOrigin(owner: owner, practiceSessionID: UUID(), mode: .tjEn)))
        XCTAssertNil(mount(receipt, WordGameLaunchOrigin(owner: owner, practiceSessionID: receipt.practiceSessionID, mode: .tjRu)))
        XCTAssertNil(mount(receipt, receipt, .uzEn, activation, .uzEn, UUID()))
        XCTAssertNil(mount(receipt, receipt, .uzEn, activation, .tjEn, activation))
        XCTAssertNil(mount(receipt, receipt, nil))
        XCTAssertEqual(mount(receipt, receipt, .tjEn, nil), receipt)
        XCTAssertNil(mount(receipt, receipt, .uzEn, nil))
        XCTAssertEqual(mount(nil, receipt, nil, nil), receipt) // pre-existing local Learn mount
        XCTAssertNil(mount(nil, receipt)) // dictionary activation cannot stand in for an owner receipt

        func current(_ latched: WordGameLaunchOrigin?, _ expected: WordGameLaunchOrigin?,
                     _ observed: WordGameLaunchOrigin?, _ initialMode: DictionaryMode?,
                     _ expectedActivation: UUID?, _ observedMode: DictionaryMode,
                     _ observedActivation: UUID) -> Bool {
            ReaderMountAdmission.stillCurrent(latched: latched, expected: expected, observed: observed,
                initialMode: initialMode, expectedDictionaryActivation: expectedActivation,
                observedDictionaryMode: observedMode, observedDictionaryActivation: observedActivation)
        }
        XCTAssertTrue(current(receipt, receipt, receipt, .uzEn, activation, .uzEn, activation))
        XCTAssertFalse(current(receipt, receipt, receipt, .uzEn, activation, .tjEn, UUID()))
        // Same displayed dictionary mode after A→B→A still has a new activation.
        XCTAssertFalse(current(receipt, receipt, receipt, .uzEn, activation, .uzEn, UUID()))
        XCTAssertFalse(current(receipt, receipt, rebound, .uzEn, activation, .uzEn, activation))
        XCTAssertFalse(current(nil, receipt, receipt, .uzEn, activation, .uzEn, activation))
        // Study and local Reader routes are independent of dictionary direction.
        XCTAssertTrue(current(receipt, receipt, receipt, .tjEn, nil, .uzRu, UUID()))
        XCTAssertTrue(current(receipt, nil, receipt, nil, nil, .uzRu, UUID()))
        XCTAssertFalse(current(receipt, nil, rebound, nil, nil, .uzRu, UUID()))
    }

    func testEveryModeOffersOnlyItsPairAndAnExistingBasePracticeSample() {
        for mode in DictionaryMode.allCases {
            let options = ReaderSamplePreset.available(for: mode)
            let partnerOptions: [ReaderSamplePreset] = mode.partner == .english ? [.cafe, .travel] : [.news]
            XCTAssertEqual(options.filter { $0.language == mode.partner }, partnerOptions)
            XCTAssertTrue(options.allSatisfy { mode.languages.contains($0.language) })
            let practice = ReaderSamplePreset.practiceSample(for: mode)
            XCTAssertNotNil(practice)
            XCTAssertEqual(practice?.language, mode.base)
            XCTAssertTrue(ReaderSamplePreset.allowsPractice(practice!, for: mode))
            XCTAssertTrue(partnerOptions.allSatisfy { !ReaderSamplePreset.allowsPractice($0, for: mode) })
            for preset in ReaderSamplePreset.allCases {
                XCTAssertTrue(options.contains(ReaderSamplePreset.resolved(preset, for: mode)))
            }
        }
        XCTAssertEqual(ReaderSamplePreset.resolved(.cafe, for: .tjEn).text,
                       "Good morning, can I have tea and fresh bread please?")
        XCTAssertFalse(ReaderSamplePreset.available(for: .tjEn).contains(.uzbekCafe))
        XCTAssertFalse(ReaderSamplePreset.available(for: .tjRu).contains(.cafe))
        XCTAssertTrue(ReaderSamplePreset.available(for: .tjEn).contains(.tajikTravel))
    }

    func testGradedReaderRequiresMatchingEnglishStudyAndReaderPair() {
        for readerMode in DictionaryMode.allCases {
            XCTAssertFalse(ReaderPairSelection.canOpenGradedReader(readerMode: readerMode, studyMode: nil))
            for studyMode in DictionaryMode.allCases {
                XCTAssertEqual(ReaderPairSelection.canOpenGradedReader(readerMode: readerMode, studyMode: studyMode),
                               readerMode == studyMode && readerMode.partner == .english)
            }
        }
    }

    func testLookupNeverUsesSuggestedPairOrForeignResult() {
        for mode in DictionaryMode.allCases {
            let foreign = Language.allCases.first { !mode.languages.contains($0) }!
            let wrong = SearchResult(id: 1, language: foreign, headword: "token", pos: nil, preview: "wrong")
            let selected = SearchResult(id: 2, language: mode.partner, headword: "token", pos: nil, preview: "selected")
            let suggestion = DictionaryMode.allCases.first { $0 != mode }!
            func hit(_ results: [SearchResult], suggestion: DictionaryMode? = nil,
                     type: SearchMatchType = .direct, languages: Set<Language>? = nil) -> SearchResult? {
                ReaderPairLookup.hit(SearchOutcome(query: "token", results: results,
                    searchedLanguages: languages ?? mode.languages, suggestedMode: suggestion, matchType: type), mode: mode)
            }
            XCTAssertNil(hit([wrong]))
            XCTAssertNil(hit([selected], suggestion: suggestion))
            XCTAssertNil(hit([selected], type: .fuzzy))
            XCTAssertNil(hit([selected], languages: [foreign]))
            XCTAssertEqual(hit([wrong, selected]), selected)
            XCTAssertEqual(hit([selected], type: .stem), selected)
            let homograph = SearchResult(id: 3, language: mode.base, headword: "token", pos: nil, preview: "base")
            let ambiguous = SearchOutcome(query: "token", results: [homograph, selected],
                searchedLanguages: mode.languages, suggestedMode: nil)
            XCTAssertNil(ReaderPairLookup.hit(ambiguous, mode: mode))
            XCTAssertEqual(ReaderPairLookup.hit(ambiguous, mode: mode, sourceLanguage: mode.partner), selected)
            XCTAssertEqual(ReaderPairLookup.hit(ambiguous, mode: mode, sourceLanguage: mode.base), homograph)
            XCTAssertNil(ReaderPairLookup.hit(ambiguous, mode: mode, sourceLanguage: foreign))
            let ambiguousStem = SearchOutcome(query: "tokens", results: [homograph, selected],
                searchedLanguages: mode.languages, suggestedMode: nil, matchType: .stem)
            XCTAssertNil(ReaderPairLookup.hit(ambiguousStem, mode: mode))
        }
    }

    func testTranslationTargetStaysWithinEveryPairInBothDirections() {
        for mode in DictionaryMode.allCases {
            for source in [mode.base, mode.partner] {
                let target = mode.translationTarget(for: source)
                let foreign = Language.allCases.first { !mode.languages.contains($0) }!
                let hit = SearchResult(id: 1, language: source, headword: "token", pos: nil, preview: "")
                let entry = Entry(id: 1, language: source, headword: "token", pos: nil, frequency: 1, topic: nil)
                let right = Translation(entryId: 2, language: target, headword: "right", pos: nil, note: nil, position: 0)
                let wrong = Translation(entryId: 3, language: foreign, headword: "wrong", pos: nil, note: nil, position: 0)
                let detail = EntryDetail(entry: entry, translations: [target: [wrong, right], foreign: [wrong]], examples: [])
                XCTAssertEqual(ReaderPairLookup.translation(for: detail, hit: hit, mode: mode), "right")
                let onlyForeign = EntryDetail(entry: entry, translations: [foreign: [wrong]], examples: [])
                XCTAssertNil(ReaderPairLookup.translation(for: onlyForeign, hit: hit, mode: mode))
                let rebound = Entry(id: 1, language: foreign, headword: "token", pos: nil, frequency: 1, topic: nil)
                XCTAssertNil(ReaderPairLookup.translation(for: EntryDetail(entry: rebound, translations: [target: [right]], examples: []), hit: hit, mode: mode))
            }
        }
    }
}
