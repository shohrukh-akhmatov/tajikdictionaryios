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
    typealias Slot = AdResources.Slot
    // Paid-feature and production-activation gate. Debug demo ads must not
    // make a paid ad-removal product available.
    static let isEnabled = false
    static let debugForceEEA = false

    static var canLoadBanners: Bool {
        let applicationID = Bundle.main.object(forInfoDictionaryKey: "GADApplicationIdentifier") as? String
        #if DEBUG
        // Unit tests must not start consent/SDK traffic merely by loading their app host.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] == nil else { return false }
        return applicationID == AdResources.demoGoogleApplicationID
        #else
        return isEnabled && !AdResources.productionGoogleApplicationID.isEmpty &&
            !AdResources.productionGoogleApplicationID.hasPrefix("ca-app-pub-3940256099942544~") &&
            applicationID == AdResources.productionGoogleApplicationID
        #endif
    }

    static func slot(for placement: BannerPlacement) -> Slot {
        #if DEBUG
        return AdResources.demo
        #else
        return AdResources.productionSlot(for: placement)
        #endif
    }

    // Legacy pacing helpers remain testable but no production call can request
    // or present an interstitial under the banner-only policy.
    static let roundsBetweenInterstitials = 3
    static let minSecondsBetweenInterstitials: TimeInterval = 180
    static let newUserGraceDays = 3
    static let newUserGraceRounds = 5
    static let maxInterstitialsPerDay = 4
}
