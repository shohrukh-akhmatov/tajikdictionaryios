import Foundation

/// Single owner-editable banner inventory. The Google app ID in the linked SDK's
/// Config/TajikDictionary-Info.plist must match the selected environment. It is
/// deliberately the sample ID until the owner supplies and verifies a real ID.
enum AdResources {
    struct Slot: Sendable {
        let yandex: String
        let admob: String
        var configured: Bool { !yandex.isEmpty || !admob.isEmpty }
    }

    // Each placement has a separate banner/ad-unit ID for each provider.
    static let production: [BannerPlacement: Slot] = [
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

    static let empty = Slot(yandex: "", admob: "")
    static let productionGoogleApplicationID = "" // Owner supplied only.
    #if DEBUG
    static let demoGoogleApplicationID = "ca-app-pub-3940256099942544~1458002511"
    static let demo = Slot(
        yandex: "demo-banner-yandex",
        admob: "ca-app-pub-3940256099942544/2435281174"
    )
    #endif

    /// Never accidentally dispatch a Google/Yandex demo unit in production.
    static func productionSlot(for placement: BannerPlacement) -> Slot {
        let slot = production[placement] ?? empty
        return Slot(
            yandex: slot.yandex.lowercased().hasPrefix("demo-") ? "" : slot.yandex,
            admob: slot.admob.hasPrefix("ca-app-pub-3940256099942544/") ? "" : slot.admob
        )
    }
}
