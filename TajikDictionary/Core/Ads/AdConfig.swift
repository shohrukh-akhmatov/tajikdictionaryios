import Foundation

/// Page-local banner inventory, identical to Android. No interstitial lane.
/// The owner must explicitly enable ads after filling the provider IDs and
/// completing consent/native verification. Empty IDs never become test IDs.
enum BannerPlacement: String, CaseIterable, Hashable, Sendable {
    case dictionaryHomeWord = "dictionary_home_word"
    case dictionaryHomeWeeklyGoal = "dictionary_home_weekly_goal"
    case wordDetailCard = "word_detail_card"
    case wordDetailExamples = "word_detail_examples"
    case grammarLibrary = "grammar_library"
    case grammarLessonEnd = "grammar_lesson_end"
    case readLibrary = "read_library"
    case learnProgress = "learn_progress"
    case searchResults = "search_results"
    case duelsLobby = "duels_lobby"
    case historyList = "history_list"
    case savedList = "saved_list"
}

enum AdConfig {
    struct Slot: Sendable {
        let yandex: String
        let admob: String
        var configured: Bool { !yandex.isEmpty || !admob.isEmpty }
    }

    // Each placement has a separate banner/ad-unit ID for each provider.
    private static let production: [BannerPlacement: Slot] = [
        .dictionaryHomeWord: .init(yandex: "", admob: ""),
        .dictionaryHomeWeeklyGoal: .init(yandex: "", admob: ""),
        .wordDetailCard: .init(yandex: "", admob: ""),
        .wordDetailExamples: .init(yandex: "", admob: ""),
        .grammarLibrary: .init(yandex: "", admob: ""),
        .grammarLessonEnd: .init(yandex: "", admob: ""),
        .readLibrary: .init(yandex: "", admob: ""),
        .learnProgress: .init(yandex: "", admob: ""),
        .searchResults: .init(yandex: "", admob: ""),
        .duelsLobby: .init(yandex: "", admob: ""),
        .historyList: .init(yandex: "", admob: ""),
        .savedList: .init(yandex: "", admob: "")
    ]

    static let isEnabled = false
    static let debugForceEEA = false
    static func slot(for placement: BannerPlacement) -> Slot {
        production[placement] ?? .init(yandex: "", admob: "")
    }

    // Legacy pacing helpers remain testable but no production call can request
    // or present an interstitial under the banner-only policy.
    static let roundsBetweenInterstitials = 3
    static let minSecondsBetweenInterstitials: TimeInterval = 180
    static let newUserGraceDays = 3
    static let newUserGraceRounds = 5
    static let maxInterstitialsPerDay = 4
}
