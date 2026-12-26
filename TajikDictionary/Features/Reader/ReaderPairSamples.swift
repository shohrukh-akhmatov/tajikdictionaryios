import Foundation

/// The visible Reader inherits the current mounted learning direction; an
/// explicit in-Reader selection overrides it locally without altering settings.
enum ReaderPairSelection {
    enum Surface { case dictionary, study }

    static func initial(surface: Surface, dictionaryMode: DictionaryMode, studyMode: DictionaryMode) -> DictionaryMode {
        switch surface {
        case .dictionary: return dictionaryMode
        case .study: return studyMode
        }
    }

    static func displayed(studyMode: DictionaryMode, initialMode: DictionaryMode? = nil,
                          localMode: DictionaryMode?) -> DictionaryMode {
        localMode ?? initialMode ?? studyMode
    }

    /// The graded story corpus is English, and its owned progress/lookup
    /// receipts are tied to the learner's current study pair.
    static func canOpenGradedReader(readerMode: DictionaryMode, studyMode: DictionaryMode?) -> Bool {
        readerMode.partner == .english && readerMode == studyMode
    }
}

/// Existing passages only: the old mixed public sample contained a Tajik
/// transliteration (rendered here in standard Cyrillic), an Uzbek paragraph,
/// two English sentences and a Russian paragraph. Separate them by language.
enum ReaderSamplePreset: CaseIterable, Hashable, Sendable {
    case cafe, travel, news, tajikTravel, uzbekCafe

    var language: Language {
        switch self {
        case .cafe, .travel: return .english
        case .news: return .russian
        case .tajikTravel: return .tajik
        case .uzbekCafe: return .uzbek
        }
    }

    var level: String {
        switch self {
        case .cafe, .uzbekCafe: return "A1"
        case .travel, .tajikTravel: return "A2"
        case .news: return "B1"
        }
    }

    var shortTitle: String { "\(level) \(language.tag)" }

    var text: String {
        switch self {
        case .cafe: return "Good morning, can I have tea and fresh bread please?"
        case .travel: return "Today I take the bus to the station and meet my friend."
        case .news: return "Сегодня утром в городе открылась новая библиотека и современный центр обучения языкам для всех возрастов."
        case .tajikTravel: return "Имрӯз ман ба бозор ва ба истгоҳ меравам. Китоб дар хона аст."
        case .uzbekCafe: return "Salom! Men bugun choy va non istayman. Rahmat, bu juda mazali."
        }
    }

    static func available(for mode: DictionaryMode) -> [Self] {
        allCases.filter { $0.language == mode.partner } + allCases.filter { $0.language == mode.base }
    }

    static func resolved(_ selection: Self, for mode: DictionaryMode) -> Self {
        if mode.languages.contains(selection.language) { return selection }
        // All five approved pairs have an existing English/Russian partner sample.
        return mode.partner == .russian ? .news : .cafe
    }

    static func practiceSample(for mode: DictionaryMode) -> Self? {
        available(for: mode).first { $0.language == mode.base }
    }

    static func allowsPractice(_ selection: Self, for mode: DictionaryMode) -> Bool {
        selection.language == mode.base
    }
}

/// No suggested pair, fuzzy match, or unrelated language is a Reader result.
/// Ordinary dictionary search may still display its language-pair suggestions.
enum ReaderPairLookup {
    static func hit(_ outcome: SearchOutcome, mode: DictionaryMode,
                    sourceLanguage: Language? = nil) -> SearchResult? {
        if let sourceLanguage, !mode.languages.contains(sourceLanguage) { return nil }
        guard outcome.suggestedMode == nil, outcome.searchedLanguages.isSubset(of: mode.languages),
              outcome.matchType == .direct || outcome.matchType == .stem else { return nil }
        let eligible = outcome.results.filter { $0.id > 0 && mode.languages.contains($0.language) &&
            outcome.searchedLanguages.contains($0.language) &&
            (sourceLanguage == nil || $0.language == sourceLanguage) }
        let key = TextNormalizer.searchKey(outcome.query)
        guard !key.isEmpty else { return nil }
        let exact = eligible.filter { TextNormalizer.searchKey($0.headword) == key }
        // Keep the dictionary's verified verb ahead of a same-language
        // adjective. Never guess across two possible source languages.
        if outcome.matchType == .direct, let verbID = outcome.inflectedVerbID, let verb = eligible.first,
           verb.id == verbID, verb.language == .english, verb.pos == .verb {
            guard exact.allSatisfy({ $0.language == verb.language }) else { return nil }
            return verb
        }
        if let first = exact.first {
            // For custom text with no known language, don't guess between
            // same-spelling words in both languages of the selected pair.
            return Set(exact.map(\.language)).count == 1 ? first : nil
        }
        guard outcome.matchType == .stem, Set(eligible.map(\.language)).count == 1,
              let first = outcome.results.first, eligible.contains(first) else { return nil }
        return first
    }

    static func translation(for detail: EntryDetail, hit: SearchResult, mode: DictionaryMode) -> String? {
        guard mode.languages.contains(hit.language), detail.entry.id == hit.id,
              detail.entry.language == hit.language,
              detail.entry.headword.utf8.elementsEqual(hit.headword.utf8) else { return nil }
        let target = mode.translationTarget(for: hit.language)
        let summary = (detail.translations[target] ?? [])
            .filter { $0.language == target }.map(\.headword)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .prefix(4).joined(separator: ", ")
        return summary.isEmpty ? nil : summary
    }
}
