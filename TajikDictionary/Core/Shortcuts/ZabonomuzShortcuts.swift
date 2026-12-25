import AppIntents
import Foundation

/// Preserve one exact user lookup value; never let reserved query punctuation
/// become a second field or bypass the existing strict ingress parser.
enum SearchWordShortcutURL {
    static func make(_ query: String?) -> URL? {
        // The existing strict parser admits at most 256 decoded UTF-8 bytes.
        // Check before constructing/escaping a URL from an external Shortcut parameter.
        guard let query, query.utf8.prefix(257).count <= 256 else { return nil }
        var components = URLComponents()
        components.scheme = BrandConfig.deepLinkScheme
        components.host = "lookup"
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url, case let .lookup(parsed)? = StrictAppLinks.parse(url),
              parsed.utf8.elementsEqual(query.utf8) else { return nil }
        return url
    }
}

struct SearchWordIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Dictionary"
    static let openAppWhenRun = true

    @Parameter(title: "Word")
    var query: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = SearchWordShortcutURL.make(query) {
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
