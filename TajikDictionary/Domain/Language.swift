import SwiftUI

/// A dictionary language matching `entries.lang` in `dictionary.sqlite`.
enum Language: String, CaseIterable, Codable, Hashable, Sendable {
    case tajik = "tg"
    case russian = "ru"
    case english = "en"
    case uzbek = "uz"

    var tag: String {
        switch self {
        case .tajik: return "TJ"
        case .russian: return "RU"
        case .english: return "EN"
        case .uzbek: return "UZ"
        }
    }

    var flag: String {
        switch self {
        case .tajik: return "🇹🇯"
        case .russian: return "🇷🇺"
        case .english: return "🇬🇧"
        case .uzbek: return "🇺🇿"
        }
    }

    var displayName: String {
        switch self {
        case .tajik: return AppLanguage.localized("Tajik")
        case .russian: return AppLanguage.localized("Russian")
        case .english: return AppLanguage.localized("English")
        case .uzbek: return AppLanguage.localized("Uzbek")
        }
    }

    var title: String { displayName }

    var speechLocaleIdentifier: String? {
        switch self {
        case .tajik: return nil
        case .russian: return "ru-RU"
        case .english: return "en-US"
        case .uzbek: return "uz-UZ"
        }
    }

    /// Scalable brand-neutral language badge color adapted for light & dark mode (never conflicts with success/error).
    var tagColor: Color {
        switch self {
        case .tajik: return Color(light: Color(red: 0.055, green: 0.455, blue: 0.565), dark: Color(red: 0.404, green: 0.910, blue: 0.976)) // #0E7490 / #67E8F9
        case .russian: return Color(light: Color(red: 0.486, green: 0.227, blue: 0.929), dark: Color(red: 0.769, green: 0.710, blue: 0.992)) // #7C3AED / #C4B5FD
        case .english: return Color(light: Color(red: 0.114, green: 0.306, blue: 0.847), dark: Color(red: 0.576, green: 0.773, blue: 0.992)) // #1D4ED8 / #93C5FD
        case .uzbek: return Color(light: Color(red: 0.706, green: 0.325, blue: 0.035), dark: Color(red: 0.988, green: 0.827, blue: 0.302)) // #B45309 / #FCD34D
        }
    }
}

/// Bidirectional dictionary and learning modes across Tajik, Uzbek, Russian, and English (`TJ ⇄ UZ` omitted).
enum DictionaryMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case tjRu
    case tjEn
    case uzRu
    case uzEn
    case ruEn

    var id: String { rawValue }

    var base: Language {
        switch self {
        case .tjRu, .tjEn: return .tajik
        case .uzEn, .uzRu: return .uzbek
        case .ruEn: return .russian
        }
    }

    var partner: Language {
        switch self {
        case .tjRu, .uzRu: return .russian
        case .tjEn, .ruEn, .uzEn: return .english
        }
    }

    var languages: Set<Language> {
        [base, partner]
    }

    var title: String {
        switch self {
        case .tjRu: return "TJ ⇄ RU"
        case .tjEn: return "TJ ⇄ EN"
        case .uzRu: return "UZ ⇄ RU"
        case .uzEn: return "UZ ⇄ EN"
        case .ruEn: return "RU ⇄ EN"
        }
    }

    var compactTitle: String {
        "\(base.tag)·\(partner.tag)"
    }

    var flagPair: String {
        "\(base.flag) \(partner.flag)"
    }

    func translationTarget(for language: Language) -> Language {
        language == base ? partner : base
    }
}

enum PartOfSpeech: String, CaseIterable, Sendable {
    case noun = "n"
    case verb = "v"
    case adjective = "adj"
    case adverb = "adv"
    case pronoun = "pron"
    case numeral = "num"
    case preposition = "prep"
    case conjunction = "conj"
    case interjection = "intj"
    case particle = "part"
    case phrase = "phr"

    var label: String {
        switch self {
        case .noun: return AppLanguage.localized("noun")
        case .verb: return AppLanguage.localized("verb")
        case .adjective: return AppLanguage.localized("adj.")
        case .adverb: return AppLanguage.localized("adv.")
        case .pronoun: return AppLanguage.localized("pron.")
        case .numeral: return AppLanguage.localized("num.")
        case .preposition: return AppLanguage.localized("prep.")
        case .conjunction: return AppLanguage.localized("conj.")
        case .interjection: return AppLanguage.localized("interj.")
        case .particle: return AppLanguage.localized("part.")
        case .phrase: return AppLanguage.localized("phrase")
        }
    }
}

private extension Color {
    init(light: Color, dark: Color) {
        self.init(UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}
