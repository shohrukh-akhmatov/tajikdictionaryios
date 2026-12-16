import Foundation

/// UI language resolution and live runtime switching for Tajik Dictionary.
///
/// Default rule (matching Somoni): if the device's primary OS language is not English (`"en"`),
/// the app interface defaults to Russian (`"ru"`). Users can explicitly choose Russian (`"ru"`),
/// Tajik (`"tg"`), or English (`"en"`) in Settings.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case russian = "ru"
    case tajik = "tg"
    case english = "en"
    case uzbek = "uz"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .russian: "Русский"
        case .tajik: "Тоҷикӣ"
        case .english: "English"
        case .uzbek: "Oʻzbekcha"
        }
    }

    var locale: Locale {
        Locale(identifier: rawValue)
    }

    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var _current: AppLanguage = defaultLanguage()
    nonisolated(unsafe) private static var bundleCache: [String: Bundle] = [:]

    static var current: AppLanguage {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _current
        }
        set {
            stateLock.lock()
            _current = newValue
            stateLock.unlock()
        }
    }

    static var currentLocale: Locale {
        current.locale
    }

    static var currentBundle: Bundle {
        bundle(for: current)
    }

    private static func bundle(for language: AppLanguage) -> Bundle {
        let code = language.rawValue
        stateLock.lock()
        if let cached = bundleCache[code] {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let resolved: Bundle
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let lprojBundle = Bundle(path: path),
           lprojBundle.path(forResource: "Localizable", ofType: "strings") != nil
            || lprojBundle.path(forResource: "Localizable", ofType: "loctable") != nil {
            resolved = lprojBundle
        } else {
            resolved = .main
        }

        stateLock.lock()
        bundleCache[code] = resolved
        stateLock.unlock()
        return resolved
    }

    /// Resolves a single language tag (`"en"`, `"en-US"`, `"ru-RU"`, `"tg-TJ"`, etc.)
    /// to `.english` iff its primary subtag is `"en"`, otherwise `.russian`.
    static func resolveDefault(languageTag: String?) -> AppLanguage {
        guard let raw = languageTag?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return .russian
        }
        let code = raw
            .replacingOccurrences(of: "-", with: "_")
            .split(separator: "_")
            .first
            .map { String($0).lowercased() }
        return code == AppLanguage.english.rawValue ? .english : .russian
    }

    /// Default UI language from `Locale.preferredLanguages`: `.english` only when the
    /// primary OS language is English, otherwise `.russian`.
    static func defaultLanguage(from preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        let primary = preferredLanguages.first {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return resolveDefault(languageTag: primary)
    }

    /// Looks up a localized string from `Localizable.xcstrings` using the currently selected [AppLanguage].
    static func localized(_ key: String.LocalizationValue, comment: StaticString? = nil) -> String {
        let language = current
        return String(localized: key, bundle: bundle(for: language), locale: language.locale, comment: comment ?? "")
    }
}
