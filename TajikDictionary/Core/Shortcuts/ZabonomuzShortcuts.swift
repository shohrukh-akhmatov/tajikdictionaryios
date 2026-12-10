import AppIntents
import Foundation

struct SearchWordIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Dictionary"
    static let openAppWhenRun = true

    @Parameter(title: "Word")
    var query: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let encoded = (query ?? "").addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if !encoded.isEmpty, let url = URL(string: "zabonomuz://lookup?q=\(encoded)") {
            NotificationCenter.default.post(name: .zabonomuzDeepLink, object: url)
        }
        return .result()
    }
}

struct StartOneMinutePracticeIntent: AppIntent {
    static let title: LocalizedStringResource = "1-Minute Practice"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = URL(string: "zabonomuz://practice") {
            NotificationCenter.default.post(name: .zabonomuzDeepLink, object: url)
        }
        return .result()
    }
}

struct ZabonomuzShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SearchWordIntent(),
            phrases: ["Search in \(.applicationName)", "Translate word in \(.applicationName)"],
            shortTitle: "Search Dictionary",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: StartOneMinutePracticeIntent(),
            phrases: ["Practice 1 minute in \(.applicationName)"],
            shortTitle: "1-Minute Practice",
            systemImageName: "bolt.fill"
        )
    }
}

extension Notification.Name {
    static let zabonomuzDeepLink = Notification.Name("zabonomuzDeepLinkNotification")
}
