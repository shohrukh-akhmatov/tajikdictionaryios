import Foundation

struct SearchResult: Identifiable, Hashable, Sendable {
    let id: Int64
    let language: Language
    let headword: String
    let pos: PartOfSpeech?
    let preview: String
}

/// Read-only phrasal expression, never an Entry or a saved-word identity.
/// phraseId belongs to phrasal_expressions.id, a separate SQLite namespace.
struct SearchPhraseHit: Identifiable, Hashable, Sendable {
    let phraseId: Int64
    let phrase: String
    let definitionEn: String
    let isExact: Bool

    var id: Int64 { phraseId }
}

enum SearchMatchType: Sendable {
    case direct
    case stem
    case fuzzy
    /// The full phrase isn't in the dictionary; results are lookups of its individual words, in query order.
    case words
}

struct SearchOutcome: Sendable {
    let query: String
    let results: [SearchResult]
    let phrases: [SearchResult]
    let searchedLanguages: Set<Language>
    let suggestedMode: DictionaryMode?
    let matchType: SearchMatchType
    let phraseHits: [SearchPhraseHit]
    /// An indexed verb for the input form, even when the spelling also has its own entry.
    let inflectedVerbID: Int64?

    init(
        query: String,
        results: [SearchResult],
        searchedLanguages: Set<Language>,
        suggestedMode: DictionaryMode?,
        matchType: SearchMatchType = .direct,
        phrases: [SearchResult] = [],
        phraseHits: [SearchPhraseHit] = [],
        inflectedVerbID: Int64? = nil
    ) {
        self.query = query
        self.results = results
        self.phrases = phrases
        self.searchedLanguages = searchedLanguages
        self.suggestedMode = suggestedMode
        self.matchType = matchType
        self.phraseHits = phraseHits
        self.inflectedVerbID = inflectedVerbID
    }

    static let empty = SearchOutcome(query: "", results: [], searchedLanguages: [], suggestedMode: nil)
}

struct TopicCount: Identifiable, Hashable, Sendable {
    var id: String { topic }
    let topic: String
    let count: Int
}

struct Entry: Identifiable, Hashable, Sendable {
    let id: Int64
    let language: Language
    let headword: String
    let pos: PartOfSpeech?
    let frequency: Int
    let topic: String?
    var stressedHeadword: String? = nil
    var cefrLevel: String? = nil
    var ipa: String? = nil
    var examTag: String? = nil
}

struct Translation: Identifiable, Hashable, Sendable {
    var id: String { "\(entryId)_\(position)" }
    let entryId: Int64
    let language: Language
    let headword: String
    let pos: PartOfSpeech?
    let note: String?
    let position: Int
}

struct Example: Identifiable, Hashable, Sendable {
    let id: Int
    let tg: String
    let ru: String?
    let en: String?
    var uz: String? = nil
}

struct EntryDetail: Sendable {
    let entry: Entry
    let translations: [Language: [Translation]]
    let examples: [Example]
    let baseVerb: SearchResult?
    let homographs: [SearchResult]
    let synonyms: [SearchResult]
    let relatedWords: [SearchResult]
    let phrases: [SearchResult]

    init(
        entry: Entry,
        translations: [Language: [Translation]],
        examples: [Example],
        baseVerb: SearchResult? = nil,
        homographs: [SearchResult] = [],
        synonyms: [SearchResult] = [],
        relatedWords: [SearchResult] = [],
        phrases: [SearchResult] = []
    ) {
        self.entry = entry
        self.translations = translations
        self.examples = examples
        self.baseVerb = baseVerb
        self.homographs = homographs
        self.synonyms = synonyms
        self.relatedWords = relatedWords
        self.phrases = phrases
    }
}

struct DictionaryInfo: Sendable {
    let dataVersion: String
    let stats: String
}

enum ProfileKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case adult = "adult"
    case child = "child"

    var id: String { rawValue }

    var defaultDailyGoal: Int {
        switch self {
        case .adult: return 10
        case .child: return 5
        }
    }

    var roundSize: Int {
        switch self {
        case .adult: return 10
        case .child: return 6
        }
    }

    static func fromCode(_ raw: String?) -> ProfileKind {
        guard let raw = raw?.lowercased() else { return .adult }
        return ProfileKind(rawValue: raw) ?? .adult
    }
}

/// Local learner profile on the device. Each profile has an isolated SwiftData learning store and learning settings.
/// Limited to `maxProfiles` (3) per device so local storage and iCloud/Google backups remain compact.
struct LearnerProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var avatar: String
    var colorHex: String
    var kind: ProfileKind
    var createdAtMs: Int64

    var isChild: Bool { kind == .child }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case avatar
        case colorHex = "color"
        case kind
        case createdAtMs = "createdAt"
    }

    init(
        id: String,
        name: String,
        avatar: String,
        colorHex: String,
        kind: ProfileKind = .adult,
        createdAtMs: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.colorHex = colorHex
        self.kind = kind
        self.createdAtMs = createdAtMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? Self.defaultProfileId
        self.name = (try? c.decode(String.self, forKey: .name)) ?? Self.defaultName
        self.avatar = (try? c.decode(String.self, forKey: .avatar)) ?? Self.defaultAvatar
        self.colorHex = (try? c.decode(String.self, forKey: .colorHex)) ?? Self.defaultColor
        let kindRaw = try? c.decode(String.self, forKey: .kind)
        self.kind = ProfileKind.fromCode(kindRaw)
        self.createdAtMs = (try? c.decode(Int64.self, forKey: .createdAtMs)) ?? 0
    }

    static let maxProfiles = 3
    static let defaultProfileId = "default"
    static let defaultName = "Me"
    static let defaultAvatar = "🦊"
    static let defaultColor = "#087653"
    static let whoIsLearningCooldownSeconds: TimeInterval = 10 * 60

    static let avatars: [String] = ["🦊", "🦁", "🐼", "🦉", "🐯", "🦋", "🚀", "🌟", "📚", "🏔️", "🎨", "⚽"]
    static let colors: [String] = ["#087653", "#1E6F9F", "#7B1FA2", "#E65100", "#C62828", "#2E7D32"]

    static func defaultProfile(name: String = defaultName, createdAtMs: Int64 = 0) -> LearnerProfile {
        LearnerProfile(
            id: defaultProfileId,
            name: name,
            avatar: defaultAvatar,
            colorHex: defaultColor,
            kind: .adult,
            createdAtMs: createdAtMs
        )
    }
}

/// Lightweight summary of a profile's learning progress for the Family Board & Profile Switcher.
struct ProfileStatsSnapshot: Codable, Equatable, Sendable {
    var profileId: String
    var currentStreakDays: Int = 0
    var longestStreakDays: Int = 0
    var totalXp: Int = 0
    var masteredCount: Int = 0
    var knownWordsCount: Int = 0
    var todayReviewed: Int = 0
    var dailyGoal: Int = 10
    var cefrCode: String = "A0"
    var lastActiveDateKey: String? = nil
    /// Current ISO week key (`"2026-W50"`), so the Family board can rank weekly results
    /// without opening the other profiles' stores (WEEKLY_CHALLENGES.md §7).
    var weeklyWeekKey: String = ""
    var weeklyScore: Int = 0
    var weeklyAccuracy: Int = 0
    var weeklyXp: Int = 0

    init(
        profileId: String,
        currentStreakDays: Int = 0,
        longestStreakDays: Int = 0,
        totalXp: Int = 0,
        masteredCount: Int = 0,
        knownWordsCount: Int = 0,
        todayReviewed: Int = 0,
        dailyGoal: Int = 10,
        cefrCode: String = "A0",
        lastActiveDateKey: String? = nil,
        weeklyWeekKey: String = "",
        weeklyScore: Int = 0,
        weeklyAccuracy: Int = 0,
        weeklyXp: Int = 0
    ) {
        self.profileId = profileId
        self.currentStreakDays = currentStreakDays
        self.longestStreakDays = longestStreakDays
        self.totalXp = totalXp
        self.masteredCount = masteredCount
        self.knownWordsCount = knownWordsCount
        self.todayReviewed = todayReviewed
        self.dailyGoal = dailyGoal
        self.cefrCode = cefrCode
        self.lastActiveDateKey = lastActiveDateKey
        self.weeklyWeekKey = weeklyWeekKey
        self.weeklyScore = weeklyScore
        self.weeklyAccuracy = weeklyAccuracy
        self.weeklyXp = weeklyXp
    }

    enum CodingKeys: String, CodingKey {
        case profileId
        case currentStreakDays
        case longestStreakDays
        case totalXp
        case masteredCount
        case knownWordsCount
        case todayReviewed
        case dailyGoal
        case cefrCode
        case lastActiveDateKey
        case weeklyWeekKey
        case weeklyScore
        case weeklyAccuracy
        case weeklyXp
    }

    /// Backward-compatible decoder: snapshots written before Weekly Challenges decode the new
    /// weekly keys as defaults (`""` / `0`), and encode(to:) stays synthesized.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            profileId: (try? c.decodeIfPresent(String.self, forKey: .profileId)) ?? LearnerProfile.defaultProfileId,
            currentStreakDays: (try? c.decodeIfPresent(Int.self, forKey: .currentStreakDays)) ?? 0,
            longestStreakDays: (try? c.decodeIfPresent(Int.self, forKey: .longestStreakDays)) ?? 0,
            totalXp: (try? c.decodeIfPresent(Int.self, forKey: .totalXp)) ?? 0,
            masteredCount: (try? c.decodeIfPresent(Int.self, forKey: .masteredCount)) ?? 0,
            knownWordsCount: (try? c.decodeIfPresent(Int.self, forKey: .knownWordsCount)) ?? 0,
            todayReviewed: (try? c.decodeIfPresent(Int.self, forKey: .todayReviewed)) ?? 0,
            dailyGoal: (try? c.decodeIfPresent(Int.self, forKey: .dailyGoal)) ?? 10,
            cefrCode: (try? c.decodeIfPresent(String.self, forKey: .cefrCode)) ?? "A0",
            lastActiveDateKey: try? c.decodeIfPresent(String.self, forKey: .lastActiveDateKey),
            weeklyWeekKey: (try? c.decodeIfPresent(String.self, forKey: .weeklyWeekKey)) ?? "",
            weeklyScore: (try? c.decodeIfPresent(Int.self, forKey: .weeklyScore)) ?? 0,
            weeklyAccuracy: (try? c.decodeIfPresent(Int.self, forKey: .weeklyAccuracy)) ?? 0,
            weeklyXp: (try? c.decodeIfPresent(Int.self, forKey: .weeklyXp)) ?? 0
        )
    }

    func practicedToday(todayDateKey: String) -> Bool {
        lastActiveDateKey == todayDateKey && todayReviewed > 0
    }
}
