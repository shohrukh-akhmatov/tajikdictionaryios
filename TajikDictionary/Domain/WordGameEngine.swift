import Foundation

/// Challenge style scales with the user's mastery stage for a word.
enum ChallengeKind: String, Sendable, Hashable {
    case multipleChoice
    case wordBuilder
    case typing
}

/// CEFR-aligned Tajik vocabulary proficiency tiers.
enum CefrLevel: String, CaseIterable, Comparable, Sendable {
    case a0 = "A0"
    case a1 = "A1"
    case a2 = "A2"
    case b1 = "B1"
    case b2 = "B2"
    case c1 = "C1"
    case c2 = "C2"

    var rank: Int {
        switch self {
        case .a0: return 0
        case .a1: return 1
        case .a2: return 2
        case .b1: return 3
        case .b2: return 4
        case .c1: return 5
        case .c2: return 6
        }
    }

    static func < (lhs: CefrLevel, rhs: CefrLevel) -> Bool {
        lhs.rank < rhs.rank
    }

    var title: String {
        switch self {
        case .a0: return AppLanguage.localized( "Starter")
        case .a1: return AppLanguage.localized( "Elementary")
        case .a2: return AppLanguage.localized( "Pre-Intermediate")
        case .b1: return AppLanguage.localized( "Intermediate")
        case .b2: return AppLanguage.localized( "Upper-Intermediate")
        case .c1: return AppLanguage.localized( "Advanced")
        case .c2: return AppLanguage.localized( "Mastery")
        }
    }

    /// Frequency ceiling in `dictionary.sqlite` (`40..100`) where new Smart Mix words start.
    var recommendedCeilingFrequency: Int {
        switch self {
        case .a0: return 100
        case .a1: return 90
        case .a2: return 82
        case .b1: return 72
        case .b2: return 62
        case .c1: return 50
        case .c2: return 40
        }
    }

    var baselineKnownWords: Int {
        switch self {
        case .a0: return 0
        case .a1: return 150
        case .a2: return 500
        case .b1: return 1500
        case .b2: return 3200
        case .c1: return 5200
        case .c2: return 8000
        }
    }
}

struct LexiconStats: Sendable {
    let totalTajik: Int
    let tier90Count: Int
    let tier80Count: Int
    let tier70Count: Int
    let tierOtherCount: Int

    static let fallback = LexiconStats(
        totalTajik: 18_447,
        tier90Count: 307,
        tier80Count: 1_534,
        tier70Count: 4_555,
        tierOtherCount: 12_051
    )
}

struct FrequencyTierProgress: Identifiable, Sendable {
    let id: String
    let label: String
    let knownCount: Int
    let totalCount: Int
}

struct DailyActivityPoint: Identifiable, Sendable {
    var id: String { dateKey }
    let dateKey: String
    let shortLabel: String
    let wordsReviewed: Int
    let studySeconds: Int
    let metGoal: Bool
}

struct PlacementQuestion: Identifiable, Hashable, Sendable {
    var id: Int64 { candidate.entryId }
    let candidate: WordCardCandidate
    let tier: Int // 1..4
    let choices: [String] // partner-language translations
}

struct PlacementAnswer: Sendable {
    let question: PlacementQuestion
    let isCorrect: Bool
}

struct PlacementResult: Sendable {
    let cefrLevel: CefrLevel
    let correctCount: Int
    let totalCount: Int
    let estimatedKnownWords: Int
    let textRecognitionPercent: Double
    let knownEntryIds: [Int64]
    let focusEntryIds: [Int64]
}

/// The original selection can be on either side of a dictionary pair.
/// Only the repository supplies the matching base-language review card.
struct SavedPracticeSource: Hashable, Sendable {
    let entryID: Int64
    let lang: String
    let headword: String
    let preview: String
}

/// Candidate Tajik vocabulary item drawn from the bundled dictionary for a learning round.
struct WordCardCandidate: Identifiable, Hashable, Sendable {
    var id: Int64 { entryId }
    let entryId: Int64
    let language: Language
    let headword: String
    let preview: String
    let pos: PartOfSpeech?
    let frequency: Int
    let topic: String?
    let exampleTg: String?
    let examplePartner: String?
    /// Usage rank of the English/Russian word this card teaches (1 = most used).
    /// `nil` when the word is outside the 50k usage lists; such cards sort after ranked ones.
    let partnerRank: Int?
    /// True when this Tajik entry is the highest-frequency Tajik word for its primary partner translation.
    let isPrimaryConcept: Bool
    /// Position in the frequency-ordered curriculum (1 = first word taught), when available.
    let curriculumRank: Int?
    let previewRu: String?
    let clozeEn: String?
    let clozeRu: String?
    let clozeTgSentence: String?
    let clozeHintEn: String?
    let clozeHintRu: String?
    let clozeAcceptedEn: [String]
    let clozeAcceptedRu: [String]
    let clozeDifficulty: Int?
    let clozeUz: String?
    let clozeHintUz: String?
    let clozeAcceptedUz: [String]
    let savedSource: SavedPracticeSource?

    var hasClozeCard: Bool { clozeEn != nil || clozeRu != nil || clozeUz != nil }

    func hasCloze(for studyMode: DictionaryMode) -> Bool {
        switch studyMode.partner {
        case .russian: return clozeRu != nil
        case .uzbek: return clozeUz != nil || clozeEn != nil
        default: return clozeEn != nil
        }
    }

    init(
        entryId: Int64,
        language: Language,
        headword: String,
        preview: String,
        pos: PartOfSpeech?,
        frequency: Int,
        topic: String?,
        exampleTg: String?,
        examplePartner: String?,
        partnerRank: Int? = nil,
        isPrimaryConcept: Bool = true,
        curriculumRank: Int? = nil,
        previewRu: String? = nil,
        clozeEn: String? = nil,
        clozeRu: String? = nil,
        clozeTgSentence: String? = nil,
        clozeHintEn: String? = nil,
        clozeHintRu: String? = nil,
        clozeAcceptedEn: [String] = [],
        clozeAcceptedRu: [String] = [],
        clozeDifficulty: Int? = nil,
        clozeUz: String? = nil,
        clozeHintUz: String? = nil,
        clozeAcceptedUz: [String] = [],
        savedSource: SavedPracticeSource? = nil
    ) {
        self.entryId = entryId
        self.language = language
        self.headword = headword
        self.preview = preview
        self.pos = pos
        self.frequency = frequency
        self.topic = topic
        self.exampleTg = exampleTg
        self.examplePartner = examplePartner
        self.partnerRank = partnerRank
        self.isPrimaryConcept = isPrimaryConcept
        self.curriculumRank = curriculumRank
        self.previewRu = previewRu
        self.clozeEn = clozeEn
        self.clozeRu = clozeRu
        self.clozeTgSentence = clozeTgSentence
        self.clozeHintEn = clozeHintEn
        self.clozeHintRu = clozeHintRu
        self.clozeAcceptedEn = clozeAcceptedEn
        self.clozeAcceptedRu = clozeAcceptedRu
        self.clozeDifficulty = clozeDifficulty
        self.clozeUz = clozeUz
        self.clozeHintUz = clozeHintUz
        self.clozeAcceptedUz = clozeAcceptedUz
        self.savedSource = savedSource
    }
}

/// Pure snapshot of a word's periodic memory state (decoupled from SwiftData for unit testing).
struct WordProgressSnapshot: Hashable, Sendable {
    let entryId: Int64
    var masteryStage: Int
    var stabilityDays: Double
    var repetitions: Int
    var lapses: Int
    var lastReviewedAt: Date?
    var nextReviewAt: Date
    var isKnownSkipped: Bool

    init(
        entryId: Int64,
        masteryStage: Int = 0,
        stabilityDays: Double = 0,
        repetitions: Int = 0,
        lapses: Int = 0,
        lastReviewedAt: Date? = nil,
        nextReviewAt: Date = .distantPast,
        isKnownSkipped: Bool = false
    ) {
        self.entryId = entryId
        self.masteryStage = masteryStage
        self.stabilityDays = stabilityDays
        self.repetitions = repetitions
        self.lapses = lapses
        self.lastReviewedAt = lastReviewedAt
        self.nextReviewAt = nextReviewAt
        self.isKnownSkipped = isKnownSkipped
    }
}

struct DailyStudySnapshot: Hashable, Sendable {
    let dateKey: String
    var wordsReviewed: Int
    var wordsLearned: Int
    var xpEarned: Int
    var roundsCompleted: Int
    var studySeconds: Int = 0
    var correctReviews: Int = 0
}

struct ClozePrompt: Hashable, Sendable {
    let prefix: String
    let target: String
    let suffix: String
    let fullSentence: String
    let hintTag: String?
    let translationTg: String?
    let translationRu: String?
    let translationRuHighlight: String?
    let isCollocation: Bool
    var translationUz: String? = nil
}

struct CharDiffCell: Hashable, Sendable {
    let char: Character
    let isMatch: Bool
}

struct GameRoundItem: Identifiable, Hashable, Sendable {
    var id: Int64 { card.entryId }
    let card: WordCardCandidate
    var challengeKind: ChallengeKind
    let choices: [String]
    let tiles: [String]
    let clozeSentence: String?
    let isNewWord: Bool
    var requiredCorrectInRound: Int = 1
    var correctInRound: Int = 0
    var hadMistakeInRound: Bool = false
    var targetAnswer: String = ""
    var buildTarget: String = ""
    var acceptedAnswers: [String] = []
    var clozeTranslation: String? = nil
    var clozePrompt: ClozePrompt? = nil
    var previewRu: String? = nil
    var isCollocation: Bool = false

    /// Require the displayed target and two genuinely wrong, distinct choices
    /// before any typing-to-selection conversion.
    var hasUsableMultipleChoices: Bool {
        guard clozePrompt != nil || !WordGameEngine.primaryTargetWord(card.preview).isEmpty else { return false }
        return WordGameEngine.hasUsableMultipleChoices(choices, target: targetAnswer,
            acceptedAnswers: [buildTarget] + acceptedAnswers + WordGameEngine.acceptedTargetAnswers(card.preview))
    }
}

enum AnswerCheckResult: Equatable, Sendable {
    case exact
    case tajikLetterNearMiss(target: String)
    case wrong
}

struct AchievementBadge: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let unlocked: Bool
}

struct GamificationSummary: Sendable {
    let totalXp: Int
    let level: Int
    let levelTitle: String
    let xpInCurrentLevel: Int
    let xpForNextLevel: Int
    let currentStreakDays: Int
    let longestStreakDays: Int
    let activeDaysCount: Int
    let totalStudySeconds: Int
    let totalReviews: Int
    let overallAccuracyPercent: Int
    let todayReviewed: Int
    let todayLearned: Int
    let dailyGoal: Int
    let encounteredCount: Int
    let learningCount: Int
    let masteredCount: Int
    let dueNowCount: Int
    let estimatedKnownWords: Int
    let textRecognitionPercent: Double
    let cefrLevel: CefrLevel
    let totalLexiconCount: Int
    let tierBreakdown: [FrequencyTierProgress]
    let recent7Days: [DailyActivityPoint]
    let badges: [AchievementBadge]
}

/// Lingvist-inspired periodic memory scheduler, Zipf coverage estimator, and placement engine.
enum WordGameEngine {
    static let daySeconds: TimeInterval = 86_400
    static let defaultRoundSize = 10
    private static let backlogThreshold = 20

    /// ACT-R / forgetting-curve inspired retrieval probability in (0, 1].
    static func retrievalProbability(stabilityDays: Double, elapsedDays: Double) -> Double {
        let safeStability = max(0.25, stabilityDays)
        let safeElapsed = max(0.0, elapsedDays)
        return pow(0.9, safeElapsed / safeStability)
    }

    /// Zipf-calibrated percentage of everyday Tajik text recognized for `effectiveKnownWords`.
    static func textRecognitionPercent(effectiveKnownWords: Double) -> Double {
        guard effectiveKnownWords > 0 else { return 0 }
        let pct = 98.5 * (1.0 - 1.0 / pow(1.0 + effectiveKnownWords / 140.0, 0.68))
        return min(99.0, max(0.0, pct))
    }

    /// Trainer ordering: build-time `curriculumRank` (`entries.learn_rank_en` / `learn_rank_ru`)
    /// first, falling back to legacy `partnerRank`, dictionary `frequency`, then entry id.
    static func trainerOrder(_ lhs: WordCardCandidate, _ rhs: WordCardCandidate) -> Bool {
        switch (lhs.curriculumRank, rhs.curriculumRank) {
        case let (left?, right?) where left != right:
            return left < right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        switch (lhs.partnerRank, rhs.partnerRank) {
        case let (left?, right?):
            if lhs.isPrimaryConcept != rhs.isPrimaryConcept { return lhs.isPrimaryConcept }
            let lhsEveryday = lhs.frequency >= 70
            let rhsEveryday = rhs.frequency >= 70
            if lhsEveryday != rhsEveryday { return lhsEveryday }
            if left != right { return left < right }
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        if lhs.frequency != rhs.frequency { return lhs.frequency > rhs.frequency }
        return lhs.entryId < rhs.entryId
    }

    private static let collocationStopwords: Set<String> = ["a", "an", "the", "of", "to"]

    private static func isGatedCollocation(
        _ item: WordCardCandidate,
        unstudiedSingleWords: Set<String>
    ) -> Bool {
        guard !unstudiedSingleWords.isEmpty else { return false }
        if let rank = item.curriculumRank, rank <= 150 { return false }
        let key = TextNormalizer.searchKey(primaryTargetWord(item.preview))
        let tokens = key.split(separator: " ").map(String.init)
            .filter { $0.count >= 2 && !collocationStopwords.contains($0) }
        guard tokens.count >= 2 else { return false }
        return tokens.contains { unstudiedSingleWords.contains($0) }
    }

    static func buildRoundQueue(
        candidates: [WordCardCandidate],
        progressById: [Int64: WordProgressSnapshot],
        now: Date = .now,
        roundSize: Int = defaultRoundSize,
        targetMaxFrequency: Int? = nil,
        preferStarterCloze: Bool = false,
        preferClozeCards: Bool = false,
        priorityHeadwords: Set<String> = []
    ) -> [WordCardCandidate] {
        let usable = candidates.filter { !$0.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty, roundSize > 0 else { return [] }

        let active = usable.filter { candidate in
            guard let p = progressById[candidate.entryId] else { return true }
            if p.isKnownSkipped && p.nextReviewAt > now {
                return false
            }
            return true
        }

        let hasAnyCloze = active.contains(where: \.hasClozeCard)
        let dueSorted = active.compactMap { candidate -> (WordCardCandidate, Double)? in
            guard let p = progressById[candidate.entryId], p.lastReviewedAt != nil else { return nil }
            guard p.nextReviewAt <= now else { return nil }
            // Ignore unpracticed non-cloze seeds left over from earlier word-only placement when cloze cards exist.
            if preferClozeCards && hasAnyCloze && p.repetitions == 0 && !candidate.hasClozeCard {
                return nil
            }
            let elapsed = now.timeIntervalSince(p.lastReviewedAt ?? now) / daySeconds
            let prob = retrievalProbability(stabilityDays: p.stabilityDays, elapsedDays: elapsed)
            return (candidate, prob)
        }
        .sorted { lhs, rhs in
            let lFocus = priorityHeadwords.contains(lhs.0.headword.lowercased())
            let rFocus = priorityHeadwords.contains(rhs.0.headword.lowercased())
            if lFocus != rFocus { return lFocus }
            if preferClozeCards && lhs.0.hasClozeCard != rhs.0.hasClozeCard {
                return lhs.0.hasClozeCard
            }
            if abs(lhs.1 - rhs.1) > 0.0001 { return lhs.1 < rhs.1 }
            return trainerOrder(lhs.0, rhs.0)
        }
        .map(\.0)

        let unstudied = active.filter { candidate in
            let p = progressById[candidate.entryId]
            return p == nil || p?.lastReviewedAt == nil
        }

        // Prioritize words starting right at the user's placement ceiling (if any), then fall back.
        func starterOrder(_ lhs: WordCardCandidate, _ rhs: WordCardCandidate) -> Bool {
            let lFocus = priorityHeadwords.contains(lhs.headword.lowercased())
            let rFocus = priorityHeadwords.contains(rhs.headword.lowercased())
            if lFocus != rFocus { return lFocus }
            if preferStarterCloze {
                let lTier = (lhs.hasClozeCard && lhs.clozeDifficulty == 1) ? 0 : (lhs.hasClozeCard ? 1 : 2)
                let rTier = (rhs.hasClozeCard && rhs.clozeDifficulty == 1) ? 0 : (rhs.hasClozeCard ? 1 : 2)
                if lTier != rTier { return lTier < rTier }
            } else if preferClozeCards && lhs.hasClozeCard != rhs.hasClozeCard {
                return lhs.hasClozeCard
            }
            return trainerOrder(lhs, rhs)
        }

        let frontierOrdered: [WordCardCandidate]
        if let ceiling = targetMaxFrequency, ceiling < 100 {
            let atOrBelow = unstudied
                .filter { $0.frequency <= ceiling }
                .sorted(by: starterOrder)
            let above = unstudied
                .filter { $0.frequency > ceiling }
                .sorted(by: starterOrder)
            frontierOrdered = atOrBelow + above
        } else {
            frontierOrdered = unstudied.sorted(by: starterOrder)
        }

        var picked: [WordCardCandidate] = []
        var pickedIds = Set<Int64>()
        var seenSentences = Set<String>()
        var deferredSameSentence: [WordCardCandidate] = []

        func tryAdd(_ item: WordCardCandidate, deferDuplicateSentence: Bool = true) {
            guard picked.count < roundSize, !pickedIds.contains(item.entryId) else { return }
            let sentKey = clozeSentenceKey(for: item)
            if deferDuplicateSentence, let sentKey, seenSentences.contains(sentKey) {
                deferredSameSentence.append(item)
                return
            }
            pickedIds.insert(item.entryId)
            if let sentKey { seenSentences.insert(sentKey) }
            picked.append(item)
        }

        if dueSorted.count >= backlogThreshold {
            for item in dueSorted where picked.count < roundSize {
                tryAdd(item, deferDuplicateSentence: true)
            }
            for item in deferredSameSentence where picked.count < roundSize {
                tryAdd(item, deferDuplicateSentence: false)
            }
            return picked
        }

        let newQuota: Int
        if dueSorted.isEmpty {
            newQuota = min(roundSize, 8)
        } else {
            newQuota = min(frontierOrdered.count, min(3, max(1, roundSize / 3)))
        }

        let dueTarget = max(0, roundSize - newQuota)
        for item in dueSorted where picked.count < dueTarget {
            tryAdd(item, deferDuplicateSentence: true)
        }

        // Runtime collocation gating: defer phrases while any component single word in the pool is still unstudied.
        var unstudiedSingleWords = Set<String>()
        for item in unstudied {
            let k = TextNormalizer.searchKey(primaryTargetWord(item.preview))
            if !k.isEmpty, !k.contains(" ") {
                unstudiedSingleWords.insert(k)
            }
        }
        var deferredPhrases: [WordCardCandidate] = []
        for item in frontierOrdered where picked.count < roundSize && !pickedIds.contains(item.entryId) {
            if isGatedCollocation(item, unstudiedSingleWords: unstudiedSingleWords) {
                deferredPhrases.append(item)
                continue
            }
            tryAdd(item, deferDuplicateSentence: true)
        }
        for item in deferredPhrases where picked.count < roundSize && !pickedIds.contains(item.entryId) {
            tryAdd(item, deferDuplicateSentence: true)
        }

        for item in dueSorted where picked.count < roundSize && !pickedIds.contains(item.entryId) {
            tryAdd(item, deferDuplicateSentence: true)
        }

        for item in deferredSameSentence where picked.count < roundSize && !pickedIds.contains(item.entryId) {
            tryAdd(item, deferDuplicateSentence: false)
        }

        if picked.isEmpty {
            let fallback = active.sorted { lhs, rhs in
                let sl = progressById[lhs.entryId]?.stabilityDays ?? 0
                let sr = progressById[rhs.entryId]?.stabilityDays ?? 0
                if abs(sl - sr) > 0.01 { return sl < sr }
                return trainerOrder(lhs, rhs)
            }
            for item in fallback.prefix(roundSize) {
                picked.append(item)
            }
        }

        return picked
    }

    static func clozeSentenceKey(for card: WordCardCandidate) -> String? {
        guard let raw = card.clozeEn ?? card.clozeRu else { return nil }
        let plain = stripClozeMarkers(raw).plain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return plain.isEmpty ? nil : plain
    }

    private static func selectDistinctSentences(
        _ ordered: [WordCardCandidate],
        limit: Int,
        avoidingSentences initialSentences: Set<String> = []
    ) -> [WordCardCandidate] {
        var picked: [WordCardCandidate] = []
        var pickedIds = Set<Int64>()
        var seenSentences = initialSentences
        var deferred: [WordCardCandidate] = []
        for item in ordered {
            if picked.count >= limit { break }
            if pickedIds.contains(item.entryId) { continue }
            if let key = clozeSentenceKey(for: item), !seenSentences.insert(key).inserted {
                deferred.append(item)
                continue
            }
            pickedIds.insert(item.entryId)
            picked.append(item)
        }
        for item in deferred {
            if picked.count >= limit { break }
            if pickedIds.insert(item.entryId).inserted {
                picked.append(item)
            }
        }
        return picked
    }

    /// Prioritizes due reviews (lowest retrieval probability first), then fills spare slots with the soonest studied words.
    static func buildDueRoundQueue(
        candidates: [WordCardCandidate],
        progressById: [Int64: WordProgressSnapshot],
        now: Date = .now,
        roundSize: Int = defaultRoundSize
    ) -> [WordCardCandidate] {
        let usable = candidates.filter { !$0.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty, roundSize > 0 else { return [] }

        let activeStudied = usable.filter { candidate in
            guard let p = progressById[candidate.entryId] else { return false }
            return !p.isKnownSkipped && p.lastReviewedAt != nil
        }

        let dueSorted = activeStudied.compactMap { candidate -> (WordCardCandidate, Double)? in
            guard let p = progressById[candidate.entryId], p.nextReviewAt <= now else { return nil }
            let elapsed = now.timeIntervalSince(p.lastReviewedAt ?? now) / daySeconds
            return (candidate, retrievalProbability(stabilityDays: p.stabilityDays, elapsedDays: elapsed))
        }
        .sorted { lhs, rhs in
            if abs(lhs.1 - rhs.1) > 0.0001 { return lhs.1 < rhs.1 }
            return trainerOrder(lhs.0, rhs.0)
        }
        .map(\.0)

        // Finish the due bucket, including repeated sentences, before admitting early reviews.
        let due = selectDistinctSentences(dueSorted, limit: roundSize)
        let remaining = roundSize - due.count
        guard remaining > 0 else { return due }

        let soonest = activeStudied
            .filter { (progressById[$0.entryId]?.nextReviewAt ?? .distantPast) > now }
            .sorted { lhs, rhs in
                let dl = progressById[lhs.entryId]?.nextReviewAt ?? .distantFuture
                let dr = progressById[rhs.entryId]?.nextReviewAt ?? .distantFuture
                if dl != dr { return dl < dr }
                return trainerOrder(lhs, rhs)
            }
        let dueSentences = Set(due.compactMap { clozeSentenceKey(for: $0) })
        return due + selectDistinctSentences(soonest, limit: remaining, avoidingSentences: dueSentences)
    }

    /// Selects the user's weakest / most-lapsed words so trouble vocabulary gets focused repetition.
    static func buildWeakRoundQueue(
        candidates: [WordCardCandidate],
        progressById: [Int64: WordProgressSnapshot],
        roundSize: Int = defaultRoundSize
    ) -> [WordCardCandidate] {
        let usable = candidates.filter { !$0.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !usable.isEmpty, roundSize > 0 else { return [] }

        let weakPool = usable.filter { candidate in
            guard let p = progressById[candidate.entryId], !p.isKnownSkipped else { return false }
            return p.lapses > 0 || (p.lastReviewedAt != nil && p.masteryStage <= 1) || p.stabilityDays < 2.0
        }
        .sorted { lhs, rhs in
            let pl = progressById[lhs.entryId]
            let pr = progressById[rhs.entryId]
            let ll = pl?.lapses ?? 0
            let lr = pr?.lapses ?? 0
            if ll != lr { return ll > lr }
            let sl = pl?.stabilityDays ?? 0
            let sr = pr?.stabilityDays ?? 0
            if abs(sl - sr) > 0.01 { return sl < sr }
            return trainerOrder(lhs, rhs)
        }

        return selectDistinctSentences(weakPool, limit: roundSize)
    }

    private static let fallbackEnDistractors = ["water", "house", "book", "time", "school", "friend"]
    private static let fallbackRuDistractors = ["вода", "дом", "книга", "время", "школа", "друг"]
    private static let glossSeparators = CharacterSet(charactersIn: ",;/")

    private static func stripParentheticalNotes(_ text: String) -> String {
        text.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
    }

    /// Extracts the primary (#1 sense-ordered) target-language word from `preview`.
    static func primaryTargetWord(_ preview: String) -> String {
        let cleaned = stripParentheticalNotes(preview)
        for part in cleaned.components(separatedBy: glossSeparators) {
            let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        return ""
    }

    /// Strips leading English infinitive `"to "` for tile building and typing hints.
    static func stripInfinitivePrefix(_ word: String) -> String {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 3 && trimmed.lowercased().hasPrefix("to ") {
            return String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// Clean target word used for Word Builder tiles and typing hints.
    static func buildTargetWord(_ preview: String) -> String {
        stripInfinitivePrefix(primaryTargetWord(preview))
    }

    /// All valid synonymous target translations from `preview` (including bare verbs without `"to "`).
    static func acceptedTargetAnswers(_ preview: String) -> [String] {
        let cleaned = stripParentheticalNotes(preview)
        var out: [String] = []
        var seen = Set<String>()
        for part in cleaned.components(separatedBy: glossSeparators) {
            let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            if seen.insert(t.lowercased()).inserted {
                out.append(t)
            }
            let bare = stripInfinitivePrefix(t)
            if !bare.isEmpty && seen.insert(bare.lowercased()).inserted {
                out.append(bare)
            }
        }
        return out
    }

    /// Short starter training ramp to help beginners build the daily habit effortlessly.
    static func recommendedRoundSize(
        completedRounds: Int?,
        profileKind: ProfileKind,
        preferredSize: Int? = nil
    ) -> Int {
        if let pref = preferredSize {
            return max(3, min(20, pref))
        }
        // Unknown historical counters do not prove a beginner session.
        // Keep a small usable round without presenting an invented count.
        guard let completedRounds else { return 5 }
        switch profileKind {
        case .adult:
            switch completedRounds {
            case ...0: return 3
            case 1: return 5
            case 2: return 7
            default: return defaultRoundSize
            }
        case .child:
            switch completedRounds {
            case ...0: return 3
            case 1: return 4
            default: return profileKind.roundSize
            }
        }
    }

    static func isStarterWarmUp(completedRounds: Int?) -> Bool {
        completedRounds.map { $0 < 3 } == true
    }

    /// Parses a cloze template containing a single `{{target}}` marker into `(prefix, target, suffix)`.
    static func parseClozeTemplate(_ template: String) -> (prefix: String, target: String, suffix: String)? {
        guard let open = template.range(of: "{{"),
              let close = template.range(of: "}}", range: open.upperBound..<template.endIndex) else {
            return nil
        }
        let target = String(template[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        let prefix = String(template[..<open.lowerBound])
        let suffix = String(template[close.upperBound...])
        if prefix.contains("{{") || suffix.contains("{{") || prefix.contains("}}") || suffix.contains("}}") {
            return nil
        }
        return (prefix, target, suffix)
    }

    /// Strips `{{` / `}}` from a template, returning the plain sentence and the extracted highlight target.
    static func stripClozeMarkers(_ template: String) -> (plain: String, target: String?) {
        if let parsed = parseClozeTemplate(template) {
            return (parsed.prefix + parsed.target + parsed.suffix, parsed.target)
        }
        let cleaned = template.replacingOccurrences(of: "{{", with: "").replacingOccurrences(of: "}}", with: "")
        return (cleaned, nil)
    }

    private static func normalizeLetterForDiff(_ ch: Character) -> String {
        let lower = String(ch).lowercased()
        return lower == "ё" ? "е" : lower
    }

    /// Lingvist-style per-character diff: green for matching letter at position, red for wrong/extra.
    static func diffCharacters(typed: String, correct: String) -> [CharDiffCell] {
        let typedChars = Array(typed)
        let correctChars = Array(correct)
        return typedChars.enumerated().map { idx, ch in
            let match = idx < correctChars.count
                && normalizeLetterForDiff(ch) == normalizeLetterForDiff(correctChars[idx])
            return CharDiffCell(char: ch, isMatch: match)
        }
    }

    static func maxHintCount(for target: String) -> Int {
        let length = target.trimmingCharacters(in: .whitespacesAndNewlines).count
        if length <= 2 { return 0 }
        if length <= 4 { return 1 }
        if length <= 7 { return 2 }
        return 3
    }

    static func maxHintRevealLength(for target: String) -> Int {
        let length = target.trimmingCharacters(in: .whitespacesAndNewlines).count
        return length <= 2 ? 0 : length - 2
    }

    static func canUseHint(currentInput: String, target: String, hintsUsed: Int) -> Bool {
        let tChars = Array(target)
        let cap = maxHintRevealLength(for: target)
        guard !tChars.isEmpty, cap > 0, hintsUsed < maxHintCount(for: target) else { return false }
        let iChars = Array(currentInput.trimmingCharacters(in: .whitespaces))
        var matchLen = 0
        while matchLen < iChars.count && matchLen < tChars.count {
            if normalizeLetterForDiff(iChars[matchLen]) != normalizeLetterForDiff(tChars[matchLen]) {
                break
            }
            matchLen += 1
        }
        var nextLen = matchLen + 1
        if nextLen < tChars.count && tChars[nextLen - 1] == " " {
            nextLen += 1
        }
        return nextLen <= cap
    }

    /// Progressive 1-letter hint capped so Hint never spoils the full word or more than half of a short word.
    static func nextHintText(currentInput: String, target: String, hintsUsed: Int = 0) -> String {
        guard canUseHint(currentInput: currentInput, target: target, hintsUsed: hintsUsed) else {
            return currentInput
        }
        let tChars = Array(target)
        let iChars = Array(currentInput.trimmingCharacters(in: .whitespaces))
        var matchLen = 0
        while matchLen < iChars.count && matchLen < tChars.count {
            if normalizeLetterForDiff(iChars[matchLen]) != normalizeLetterForDiff(tChars[matchLen]) {
                break
            }
            matchLen += 1
        }
        var nextLen = min(maxHintRevealLength(for: target), matchLen + 1)
        if nextLen < maxHintRevealLength(for: target) && tChars[nextLen - 1] == " " {
            nextLen = min(maxHintRevealLength(for: target), nextLen + 1)
        }
        return String(tChars.prefix(nextLen))
    }

    /// Lingvist-style recall: adult cards always require typing the missing word/collocation
    /// inside an incomplete sentence (child profiles override to multiple choice in `WordGameView`).
    static func challengeKind(for masteryStage: Int, headword: String) -> ChallengeKind {
        .typing
    }

    /// Builds a parsed sentence cloze prompt and accepted answer list for either trainer or placement cards.
    static func clozePromptAndAnswers(
        for card: WordCardCandidate,
        studyMode: DictionaryMode
    ) -> (prompt: ClozePrompt, acceptedAnswers: [String])? {
        let isEnPartner = studyMode.partner == .english
        let showRuSupport = isEnPartner && studyMode.base != .russian
        let activeTemplate = isEnPartner ? card.clozeEn : card.clozeRu
        guard let template = activeTemplate, let parsed = parseClozeTemplate(template) else {
            return nil
        }
        let target = parsed.target
        let ruStripped = card.clozeRu.map(stripClozeMarkers)
        let uzPlain = card.clozeUz.map { stripClozeMarkers($0).plain.trimmingCharacters(in: .whitespacesAndNewlines) }
        let extraAccepted = isEnPartner ? card.clozeAcceptedEn : card.clozeAcceptedRu
        var accepted: [String] = []
        var seenAcc = Set<String>()
        for candidateAns in [target] + extraAccepted {
            let trimmed = candidateAns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seenAcc.insert(trimmed.lowercased()).inserted {
                accepted.append(trimmed)
            }
        }
        let isColloc = target.contains(" ") || card.headword.contains(" ")
        let hintTagRaw = isEnPartner ? card.clozeHintEn : card.clozeHintRu
        let hintTag = hintTagRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tgSent = card.clozeTgSentence?.trimmingCharacters(in: .whitespacesAndNewlines)

        let prompt = ClozePrompt(
            prefix: parsed.prefix,
            target: target,
            suffix: parsed.suffix,
            fullSentence: parsed.prefix + target + parsed.suffix,
            hintTag: hintTag?.isEmpty == true ? nil : hintTag,
            translationTg: tgSent?.isEmpty == true ? nil : tgSent,
            translationRu: isEnPartner ? ruStripped?.plain : nil,
            translationRuHighlight: showRuSupport ? ruStripped?.target : nil,
            isCollocation: isColloc,
            translationUz: uzPlain?.isEmpty == true ? nil : uzPlain
        )
        return (prompt, accepted)
    }

    static func makeRoundItems(
        selected: [WordCardCandidate],
        allPool: [WordCardCandidate],
        fallbackDistractors: [String],
        progressById: [Int64: WordProgressSnapshot],
        studyMode: DictionaryMode = .tjEn
    ) -> [GameRoundItem] {
        // Dictionary previews must target the same language as the question.
        // Fallback strings have no per-row language tag, so admit them only
        // from a nonempty, uniformly scoped originating pool.
        let poolsByTarget = Dictionary(grouping: allPool.filter { studyMode.languages.contains($0.language) }) {
            studyMode.translationTarget(for: $0.language)
        }
        func alternatives(for targetLanguage: Language?) -> (pool: [WordCardCandidate], fallback: [String]) {
            guard let targetLanguage, let pool = poolsByTarget[targetLanguage] else { return ([], []) }
            return (pool, pool.count == allPool.count ? fallbackDistractors : [])
        }
        return selected.map { card in
            let existing = progressById[card.entryId]
            let stage = existing?.masteryStage ?? 0
            let primary = primaryTargetWord(card.preview)
            let fallbackTarget = primary.isEmpty ? card.headword : primary
            let cleanBuild = buildTargetWord(card.preview)
            let fallbackBuild = cleanBuild.isEmpty ? fallbackTarget : cleanBuild
            let fallbackAccepted = acceptedTargetAnswers(card.preview)
            let targetLanguage = studyMode.languages.contains(card.language)
                ? studyMode.translationTarget(for: card.language) : nil

            if let clozeData = clozePromptAndAnswers(for: card, studyMode: studyMode) {
                let prompt = clozeData.prompt
                // clozePromptAndAnswers selects the partner-language template,
                // independent of the card's dictionary lookup direction.
                let clozeAlternatives = alternatives(for: studyMode.partner)
                return GameRoundItem(
                    card: card,
                    challengeKind: challengeKind(for: stage, headword: prompt.target),
                    choices: makeChoices(for: card, pool: clozeAlternatives.pool,
                                         fallbackDistractors: clozeAlternatives.fallback,
                                         targetLanguage: studyMode.partner, clozeTarget: prompt.target,
                                         clozeAcceptedAnswers: clozeData.acceptedAnswers),
                    tiles: makeTiles(for: prompt.target),
                    clozeSentence: "\(prompt.prefix)____\(prompt.suffix)",
                    isNewWord: existing?.lastReviewedAt == nil,
                    targetAnswer: prompt.target,
                    buildTarget: prompt.target,
                    acceptedAnswers: clozeData.acceptedAnswers,
                    clozeTranslation: prompt.translationTg,
                    clozePrompt: prompt,
                    previewRu: (studyMode.partner == .english && studyMode.base != .russian) ? card.previewRu : nil,
                    isCollocation: prompt.isCollocation
                )
            }

            let dictionaryAlternatives = alternatives(for: targetLanguage)
            let choices = makeChoices(for: card, pool: dictionaryAlternatives.pool,
                                      fallbackDistractors: dictionaryAlternatives.fallback,
                                      targetLanguage: targetLanguage)
            let tiles = makeTiles(for: fallbackBuild)
            let partnerCloze = makeClozeSentence(exampleTg: card.examplePartner, targetHeadword: fallbackBuild)
                ?? makeClozeSentence(exampleTg: card.examplePartner, targetHeadword: fallbackTarget)
            let tgCloze = makeClozeSentence(exampleTg: card.exampleTg, targetHeadword: card.headword)
            let cloze = partnerCloze ?? tgCloze
            let clozeTranslation: String?
            if partnerCloze != nil, let exTg = card.exampleTg?.trimmingCharacters(in: .whitespacesAndNewlines), !exTg.isEmpty {
                clozeTranslation = exTg
            } else {
                clozeTranslation = nil
            }
            let isColloc = fallbackBuild.contains(" ") || card.headword.contains(" ")

            return GameRoundItem(
                card: card,
                challengeKind: challengeKind(for: stage, headword: fallbackBuild),
                choices: choices,
                tiles: tiles,
                clozeSentence: cloze,
                isNewWord: existing?.lastReviewedAt == nil,
                targetAnswer: fallbackTarget,
                buildTarget: fallbackBuild,
                acceptedAnswers: fallbackAccepted.isEmpty ? [fallbackTarget] : fallbackAccepted,
                clozeTranslation: clozeTranslation,
                clozePrompt: nil,
                previewRu: (studyMode.partner == .english && studyMode.base != .russian) ? card.previewRu : nil,
                isCollocation: isColloc
            )
        }
    }

    static func makeChoices(
        for card: WordCardCandidate,
        pool: [WordCardCandidate],
        fallbackDistractors: [String],
        targetLanguage: Language? = nil,
        clozeTarget: String? = nil,
        clozeAcceptedAnswers: [String] = []
    ) -> [String] {
        let primary = primaryTargetWord(card.preview)
        let correctChoice = clozeTarget ?? (primary.isEmpty ? card.headword : primary)
        let excludedAnswers = clozeAcceptedAnswers + acceptedTargetAnswers(card.preview)
        var seenNormalized = Set(([correctChoice] + excludedAnswers).map(choiceIdentity))
        var distractors: [String] = []

        func admitDistractor(_ candidate: String) -> Bool {
            let key = choiceIdentity(candidate)
            guard !key.isEmpty, !seenNormalized.contains(key),
                  isMeaningfulDistractor(candidate, target: correctChoice, acceptedAnswers: excludedAnswers) else { return false }
            return seenNormalized.insert(key).inserted
        }

        let samePos = pool
            .filter { $0.entryId != card.entryId && $0.pos == card.pos }
            .sorted { abs($0.frequency - card.frequency) < abs($1.frequency - card.frequency) }
        for item in samePos {
            let choice = primaryTargetWord(item.preview)
            // A missing translation cannot mint a target-language distractor
            // from the source headword.
            if admitDistractor(choice) {
                distractors.append(choice)
                if distractors.count == 3 { break }
            }
        }

        if distractors.count < 3 {
            let anyPool = pool
                .filter { $0.entryId != card.entryId }
                .shuffled()
            for item in anyPool {
                let choice = primaryTargetWord(item.preview)
                if admitDistractor(choice) {
                    distractors.append(choice)
                    if distractors.count == 3 { break }
                }
            }
        }

        if distractors.count < 3 {
            for word in fallbackDistractors.shuffled() {
                let cleanPrimary = primaryTargetWord(word)
                let clean = cleanPrimary.isEmpty ? word.trimmingCharacters(in: .whitespacesAndNewlines) : cleanPrimary
                if admitDistractor(clean) {
                    distractors.append(clean)
                    if distractors.count == 3 { break }
                }
            }
        }

        if distractors.count < 3 {
            // Alphabet alone cannot distinguish English/Uzbek or Russian/Tajik.
            // Use the explicit target language; absent that proof, no built-ins.
            let builtIn: [String]
            switch targetLanguage {
            case .some(.english): builtIn = fallbackEnDistractors
            case .some(.russian): builtIn = fallbackRuDistractors
            default: builtIn = []
            }
            for word in builtIn {
                if admitDistractor(word) {
                    distractors.append(word)
                    if distractors.count == 3 { break }
                }
            }
        }

        return ([correctChoice] + distractors).shuffled()
    }

    private enum ChoiceScript: Equatable { case latin, cyrillic }

    private static func choiceIdentity(_ choice: String) -> String {
        normalizeTypingExact(stripInfinitivePrefix(choice))
    }

    /// Reject nonletter-only, unsupported and mixed-script options; a false
    /// result from a Latin-only detector is not evidence of Cyrillic text.
    private static func choiceScript(_ text: String) -> ChoiceScript? {
        var letters = ""
        for scalar in normalizeTypingExact(text).unicodeScalars {
            // Uzbek uses the modifier turned comma as an apostrophe.
            if scalar.value == 0x02BB || CharacterSet.nonBaseCharacters.contains(scalar) { continue }
            if CharacterSet.letters.contains(scalar) { letters.unicodeScalars.append(scalar) }
        }
        guard !letters.isEmpty else { return nil }
        // ICU script properties, not a broad alphabet-block guess.
        if letters.range(of: #"\A\p{Latin}+\z"#, options: .regularExpression) != nil { return .latin }
        if letters.range(of: #"\A\p{Cyrillic}+\z"#, options: .regularExpression) != nil { return .cyrillic }
        return nil
    }

    private static func isMeaningfulDistractor(_ candidate: String, target: String,
                                                acceptedAnswers: [String]) -> Bool {
        guard !choiceIdentity(candidate).isEmpty, let script = choiceScript(target),
              choiceScript(candidate) == script,
              normalizeTypingExact(candidate).contains(" ") == normalizeTypingExact(target).contains(" "),
              checkTypedAnswer(input: candidate, target: target, acceptedAnswers: acceptedAnswers) == .wrong else {
            return false
        }
        return true
    }

    static func hasUsableMultipleChoices(_ choices: [String], target: String,
                                         acceptedAnswers: [String]) -> Bool {
        guard (3...4).contains(choices.count), choiceScript(target) != nil,
              choices.filter({ $0.caseInsensitiveCompare(target) == .orderedSame }).count == 1 else { return false }
        let keys = choices.map(choiceIdentity)
        guard keys.allSatisfy({ !$0.isEmpty }), Set(keys).count == keys.count else { return false }
        return choices.allSatisfy { choice in
            choice.caseInsensitiveCompare(target) == .orderedSame ||
                isMeaningfulDistractor(choice, target: target, acceptedAnswers: acceptedAnswers)
        }
    }

    static func makeTiles(for headword: String) -> [String] {
        let chars = Array(headword.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return [] }

        let chunkSize = chars.count <= 6 ? 1 : 2
        var tiles: [String] = []
        var idx = 0
        while idx < chars.count {
            let end = min(chars.count, idx + chunkSize)
            tiles.append(String(chars[idx..<end]))
            idx = end
        }
        guard tiles.count > 1 else { return tiles }
        var shuffled = tiles.shuffled()
        if shuffled == tiles {
            shuffled.reverse()
        }
        return shuffled
    }

    static func makeClozeSentence(exampleTg: String?, targetHeadword: String) -> String? {
        guard let example = exampleTg?.trimmingCharacters(in: .whitespacesAndNewlines),
              !example.isEmpty else { return nil }
        let target = targetHeadword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: target)
        // Match only at start of a word (never mid-word like "он" inside "китобхона").
        let pattern = "(?iu)(?<!\\p{L})\(escaped)\\p{L}*"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let fullRange = NSRange(example.startIndex..<example.endIndex, in: example)
        guard let match = regex.firstMatch(in: example, range: fullRange),
              let swiftRange = Range(match.range, in: example) else {
            return nil
        }
        return example.replacingCharacters(in: swiftRange, with: "____")
    }

    private static func normalizeTypingExact(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "ʼ", with: "'")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
    }

    static func checkTypedAnswer(
        input: String,
        target: String,
        acceptedAnswers: [String] = []
    ) -> AnswerCheckResult {
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else { return .wrong }

        var candidates: [String] = []
        var seen = Set<String>()
        func addCandidate(_ raw: String) {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            if seen.insert(t.lowercased()).inserted {
                candidates.append(t)
            }
            let bare = stripInfinitivePrefix(t)
            if !bare.isEmpty && seen.insert(bare.lowercased()).inserted {
                candidates.append(bare)
            }
        }
        addCandidate(trimmedTarget)
        for syn in acceptedAnswers {
            addCandidate(syn)
        }

        let normExactInput = normalizeTypingExact(trimmedInput)
        if candidates.contains(where: { normalizeTypingExact($0) == normExactInput }) {
            return .exact
        }

        let normInput = TextNormalizer.searchKey(trimmedInput)
        for cand in candidates {
            let normTarget = TextNormalizer.searchKey(cand)
            if !normInput.isEmpty && normInput == normTarget {
                return .tajikLetterNearMiss(target: cand)
            }
            if !TajikTransliterator.looksLatin(cand) && TajikTransliterator.looksLatin(trimmedInput) {
                let translitKey = TextNormalizer.searchKey(TajikTransliterator.fromLatin(trimmedInput))
                if !translitKey.isEmpty && translitKey == normTarget {
                    return .tajikLetterNearMiss(target: cand)
                }
            }
            if normTarget.count >= 5 && withinOneEdit(normInput, normTarget) {
                return .tajikLetterNearMiss(target: cand)
            }
        }
        return .wrong
    }

    static func withinOneEdit(_ a: String, _ b: String) -> Bool {
        let ac = Array(a)
        let bc = Array(b)
        if abs(ac.count - bc.count) > 1 { return false }
        let (s, l) = ac.count <= bc.count ? (ac, bc) : (bc, ac)
        var i = 0
        var j = 0
        var edits = 0
        while i < s.count && j < l.count {
            if s[i] == l[j] {
                i += 1
                j += 1
                continue
            }
            edits += 1
            if edits > 1 { return false }
            if s.count == l.count { i += 1 }
            j += 1
        }
        return edits + (l.count - j) + (s.count - i) <= 1
    }

    /// Offline deterministic explanation for why a typed or selected answer missed the prompt.
    static func diagnoseMistake(
        attempt: String,
        target: String,
        headword: String,
        preview: String,
        posLabel: String? = nil,
        hintTag: String? = nil,
        example: String? = nil,
        localizedPresentation: Bool = false
    ) -> String {
        let cleanAttempt = attempt.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let posPart = (posLabel?.isEmpty == false) ? " (\(posLabel!))" : ""
        let hintPart = (hintTag?.isEmpty == false) ? " [\(hintTag!)]" : ""
        let exPart = (example?.isEmpty == false) ? (localizedPresentation ? "\n" + AppLanguage.localized("Example: \(example!)") : "\nExample: \(example!)") : ""
        if cleanAttempt.isEmpty {
            return localizedPresentation ? AppLanguage.localized("\"\(headword)\"\(posPart) maps to \"\(cleanTarget)\"\(hintPart) (\(preview)).\(exPart)") : "\"\(headword)\"\(posPart) maps to \"\(cleanTarget)\"\(hintPart) (\(preview)).\(exPart)"
        }
        if cleanAttempt.caseInsensitiveCompare(cleanTarget) != .orderedSame,
           stripInfinitivePrefix(cleanAttempt).caseInsensitiveCompare(stripInfinitivePrefix(cleanTarget)) == .orderedSame {
            return localizedPresentation ? AppLanguage.localized("Form check: \"\(cleanAttempt)\" shares the root, but this prompt expects \"\(cleanTarget)\"\(hintPart).\(exPart)") : "Form check: \"\(cleanAttempt)\" shares the root, but this prompt expects \"\(cleanTarget)\"\(hintPart).\(exPart)"
        }
        let normAttempt = TextNormalizer.searchKey(cleanAttempt)
        let normTarget = TextNormalizer.searchKey(cleanTarget)
        if !normAttempt.isEmpty, normAttempt == normTarget || withinOneEdit(normAttempt, normTarget) {
            return localizedPresentation ? AppLanguage.localized("Close spelling: you wrote \"\(cleanAttempt)\", expected \"\(cleanTarget)\" for \"\(headword)\"\(posPart).\(exPart)") : "Close spelling: you wrote \"\(cleanAttempt)\", expected \"\(cleanTarget)\" for \"\(headword)\"\(posPart).\(exPart)"
        }
        let otherSenses = acceptedTargetAnswers(preview)
        if otherSenses.contains(where: { $0.caseInsensitiveCompare(cleanAttempt) == .orderedSame }) {
            return localizedPresentation ? AppLanguage.localized("Context match: \"\(cleanAttempt)\" is a related meaning of \"\(headword)\", while this sentence uses \"\(cleanTarget)\"\(hintPart).\(exPart)") : "Context match: \"\(cleanAttempt)\" is a related meaning of \"\(headword)\", while this sentence uses \"\(cleanTarget)\"\(hintPart).\(exPart)"
        }
        return localizedPresentation ? AppLanguage.localized("You answered \"\(cleanAttempt)\". \"\(headword)\"\(posPart) means \"\(preview)\" — here the target is \"\(cleanTarget)\"\(hintPart).\(exPart)") : "You answered \"\(cleanAttempt)\". \"\(headword)\"\(posPart) means \"\(preview)\" — here the target is \"\(cleanTarget)\"\(hintPart).\(exPart)"
    }

    static func evaluateAnswer(
        existing: WordProgressSnapshot?,
        entryId: Int64,
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        responseMs: Int64,
        wasRetriedInRound: Bool,
        now: Date = .now
    ) -> (updated: WordProgressSnapshot, xpAwarded: Int, newlyLearned: Bool) {
        var state = existing ?? WordProgressSnapshot(entryId: entryId)
        let wasUnlearned = state.lastReviewedAt == nil

        if !isCorrect {
            state.lapses += 1
            state.masteryStage = max(0, state.masteryStage - 1)
            state.stabilityDays = max(0.25, state.stabilityDays * 0.35)
            state.lastReviewedAt = now
            state.nextReviewAt = now.addingTimeInterval(0.25 * daySeconds)
            return (state, 0, false)
        }

        state.repetitions += 1
        let xp: Int
        if wasRetriedInRound || usedHintOrNearMiss {
            state.stabilityDays = state.stabilityDays < 0.5 ? 0.5 : max(1.0, state.stabilityDays * 1.35)
            xp = 5
        } else if responseMs < 5_000 {
            state.masteryStage = min(4, state.masteryStage + 1)
            let base = state.stabilityDays <= 0 ? 1.0 : state.stabilityDays
            state.stabilityDays = max(1.5, base * 2.4)
            xp = 15
        } else {
            state.masteryStage = min(4, state.masteryStage + 1)
            let base = state.stabilityDays <= 0 ? 1.0 : state.stabilityDays
            state.stabilityDays = max(1.0, base * 1.85)
            xp = 10
        }
        state.lastReviewedAt = now
        state.nextReviewAt = now.addingTimeInterval(state.stabilityDays * daySeconds)
        return (state, xp, wasUnlearned)
    }

    /// Maps classic flip-flashcard SM-2 ratings onto periodic mastery & daily XP stats.
    static func evaluateClassicFlashcard(
        existing: WordProgressSnapshot?,
        entryId: Int64,
        rating: ReviewRating,
        intervalDays: Int,
        nextDue: Date,
        now: Date = .now
    ) -> (updated: WordProgressSnapshot, xpAwarded: Int, newlyLearned: Bool, isCorrect: Bool) {
        var state = existing ?? WordProgressSnapshot(entryId: entryId)
        let wasUnlearned = state.lastReviewedAt == nil
        let isCorrect = rating != .again

        state.repetitions += 1
        state.lastReviewedAt = now
        state.nextReviewAt = nextDue
        state.isKnownSkipped = false

        let xp: Int
        switch rating {
        case .again:
            state.lapses += 1
            state.masteryStage = max(0, state.masteryStage - 1)
            state.stabilityDays = max(0.25, min(0.5, Double(max(1, intervalDays)) * 0.5))
            xp = 0
        case .good:
            state.masteryStage = min(4, max(1, state.masteryStage + 1))
            state.stabilityDays = max(1.0, Double(intervalDays))
            xp = 8
        case .easy:
            state.masteryStage = min(4, state.masteryStage + 1)
            state.stabilityDays = max(2.0, Double(intervalDays))
            xp = 12
        }

        return (state, xp, wasUnlearned, isCorrect)
    }

    /// Re-inserts a missed word a few positions later so the user practices it until learned.
    static func reinsertIndex(remainingCount: Int) -> Int {
        min(3, max(0, remainingCount))
    }

    // MARK: - Placement Level Test

    private static func previewGlossTokens(_ preview: String) -> Set<String> {
        let parts = preview
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return Set(parts)
    }

    static func buildPlacementQuestions(pool: [WordCardCandidate]) -> [PlacementQuestion] {
        let usable = pool.filter { !$0.preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let usesCurriculum = usable.contains { $0.curriculumRank != nil }

        let tierBuckets: [(Int, [WordCardCandidate])]
        if usesCurriculum {
            let ranges: [(Int, ClosedRange<Int>)] = [
                (1, 1...250),
                (2, 251...1000),
                (3, 1001...3000),
                (4, 3001...Int.max),
            ]
            tierBuckets = ranges.map { tier, range in
                let matches = usable.filter {
                    if let rank = $0.curriculumRank { return range.contains(rank) }
                    return false
                }
                return (tier, matches)
            }
        } else {
            let ranges: [(Int, ClosedRange<Int>)] = [
                (1, 90...100),
                (2, 80...89),
                (3, 70...79),
                (4, 40...69),
            ]
            tierBuckets = ranges.map { tier, range in
                (tier, usable.filter { range.contains($0.frequency) })
            }
        }

        var questions: [PlacementQuestion] = []
        var usedIds = Set<Int64>()

        for (tier, bucket) in tierBuckets {
            let tierWords = bucket
                .filter { !usedIds.contains($0.entryId) }
                .shuffled()
            for candidate in tierWords.prefix(3) {
                usedIds.insert(candidate.entryId)
                let candidateTokens = previewGlossTokens(candidate.preview)
                var seenMeaning = Set<String>([candidate.preview.lowercased()])
                var distractors: [String] = []
                for other in usable.shuffled() where other.entryId != candidate.entryId {
                    let key = other.preview.lowercased()
                    let otherTokens = previewGlossTokens(other.preview)
                    if !candidateTokens.isDisjoint(with: otherTokens) { continue }
                    if seenMeaning.insert(key).inserted {
                        distractors.append(other.preview)
                        if distractors.count == 3 { break }
                    }
                }
                let choices = ([candidate.preview] + distractors).shuffled()
                questions.append(PlacementQuestion(candidate: candidate, tier: tier, choices: choices))
            }
        }
        return questions
    }

    static func evaluatePlacement(answers: [PlacementAnswer]) -> PlacementResult {
        func passedTier(_ tier: Int) -> Bool {
            let group = answers.filter { $0.question.tier == tier }
            guard !group.isEmpty else { return false }
            let right = group.filter(\.isCorrect).count
            let required = min(group.count, max(2, (group.count + 1) / 2))
            return right >= required
        }

        let level: CefrLevel
        if passedTier(1) && passedTier(2) && passedTier(3) && passedTier(4) {
            level = .b2
        } else if passedTier(1) && passedTier(2) && passedTier(3) {
            level = .b1
        } else if passedTier(1) && passedTier(2) {
            level = .a2
        } else if passedTier(1) {
            level = .a1
        } else {
            level = .a0
        }

        let correctCount = answers.filter(\.isCorrect).count
        let knownIds = answers.filter(\.isCorrect).map(\.question.candidate.entryId)
        let focusIds = answers.filter { !$0.isCorrect }.map(\.question.candidate.entryId)
        let estimatedWords = level.baselineKnownWords + knownIds.count
        let coverage = textRecognitionPercent(effectiveKnownWords: Double(estimatedWords))

        return PlacementResult(
            cefrLevel: level,
            correctCount: correctCount,
            totalCount: answers.count,
            estimatedKnownWords: estimatedWords,
            textRecognitionPercent: coverage,
            knownEntryIds: knownIds,
            focusEntryIds: focusIds
        )
    }

    // MARK: - Summary & Formatting

    static func dateKey(for date: Date = .now, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func formatStudyDuration(seconds: Int) -> String {
        if seconds < 60 {
            return "\(max(0, seconds))s"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remMin = minutes % 60
        return remMin > 0 ? "\(hours)h \(remMin)m" : "\(hours)h"
    }

    /// Round selection is not a lifetime statistic. Unknown history may use
    /// a neutral size, but must not become a fabricated count or starter claim.
    static func checkedCompletedRounds(logs: [DailyStudySnapshot]) -> Int? {
        var seen = Set<String>()
        var total = 0
        for row in logs {
            guard !row.dateKey.isEmpty, seen.insert(row.dateKey).inserted,
                  row.roundsCompleted >= 0 else { return nil }
            let next = total.addingReportingOverflow(row.roundsCompleted)
            guard !next.overflow else { return nil }
            total = next.partialValue
        }
        return total
    }

    /// An ambiguous day or impossible counter invalidates lifetime totals.
    /// Never deduplicate, saturate, or write repaired values into the store.
    private struct CheckedDailyAggregate {
        var byKey: [String: DailyStudySnapshot] = [:]
        var xp = 0
        var seconds = 0
        var reviews = 0
        var correct = 0
        var rounds = 0

        init?(_ rows: [DailyStudySnapshot]) {
            for row in rows {
                guard !row.dateKey.isEmpty,
                      byKey.updateValue(row, forKey: row.dateKey) == nil,
                      row.wordsReviewed >= 0, row.wordsLearned >= 0,
                      row.xpEarned >= 0, row.studySeconds >= 0,
                      row.roundsCompleted >= 0,
                      (0...row.wordsReviewed).contains(row.correctReviews) else { return nil }
                let newXP = xp.addingReportingOverflow(row.xpEarned)
                let newSeconds = seconds.addingReportingOverflow(row.studySeconds)
                let newReviews = reviews.addingReportingOverflow(row.wordsReviewed)
                let newCorrect = correct.addingReportingOverflow(row.correctReviews)
                let newRounds = rounds.addingReportingOverflow(row.roundsCompleted)
                guard !newXP.overflow, !newSeconds.overflow, !newReviews.overflow,
                      !newCorrect.overflow, !newRounds.overflow else { return nil }
                xp = newXP.partialValue
                seconds = newSeconds.partialValue
                reviews = newReviews.partialValue
                correct = newCorrect.partialValue
                rounds = newRounds.partialValue
            }
        }
    }

    static func computeSummary(
        progress: [WordProgressSnapshot],
        logs: [DailyStudySnapshot],
        dailyGoal: Int,
        lexiconStats: LexiconStats = .fallback,
        placementLevel: CefrLevel? = nil,
        placementBaselineWords: Int = 0,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> GamificationSummary? {
        guard let aggregate = CheckedDailyAggregate(logs),
              placementBaselineWords >= 0, now.timeIntervalSinceReferenceDate.isFinite,
              lexiconStats.totalTajik >= 0, lexiconStats.tier90Count >= 0,
              lexiconStats.tier80Count >= 0, lexiconStats.tier70Count >= 0,
              lexiconStats.tierOtherCount >= 0 else { return nil }
        let totalXp = aggregate.xp
        let levelStep = 100
        let level = max(1, (totalXp / levelStep) + 1)
        let xpInCurrentLevel = totalXp % levelStep

        let levelTitle: String
        switch level {
        case 1: levelTitle = AppLanguage.localized( "Novice")
        case 2: levelTitle = AppLanguage.localized( "Explorer")
        case 3: levelTitle = AppLanguage.localized( "Learner")
        case 4: levelTitle = AppLanguage.localized( "Speaker")
        case 5: levelTitle = AppLanguage.localized( "Scholar")
        default: levelTitle = AppLanguage.localized( "Master")
        }

        let activeDays = Set(logs.filter { $0.wordsReviewed > 0 }.map(\.dateKey))
        let todayKey = dateKey(for: now, calendar: calendar)
        let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now) ?? now
        let yesterdayKey = dateKey(for: yesterdayDate, calendar: calendar)

        var currentStreak = 0
        if activeDays.contains(todayKey) || activeDays.contains(yesterdayKey) {
            var cursor = activeDays.contains(todayKey) ? now : yesterdayDate
            while activeDays.contains(dateKey(for: cursor, calendar: calendar)) {
                currentStreak += 1
                guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
                cursor = prev
            }
        }

        let sortedKeys = activeDays.sorted()
        var longestStreak = currentStreak
        var running = 0
        var previousDate: Date?
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        for key in sortedKeys {
            if let d = formatter.date(from: key) {
                if let prev = previousDate,
                   let nextExpected = calendar.date(byAdding: .day, value: 1, to: prev),
                   calendar.isDate(d, inSameDayAs: nextExpected) {
                    running += 1
                } else {
                    running = 1
                }
                longestStreak = max(longestStreak, running)
                previousDate = d
            }
        }

        let todayLog = aggregate.byKey[todayKey]
        let todayReviewed = todayLog?.wordsReviewed ?? 0
        let todayLearned = todayLog?.wordsLearned ?? 0
        let totalStudySeconds = aggregate.seconds
        let totalReviews = aggregate.reviews
        let totalCorrect = aggregate.correct
        let accuracyPct = totalReviews > 0 ? Int((Double(totalCorrect) / Double(totalReviews) * 100.0).rounded()) : 0

        let encountered = progress.filter { $0.lastReviewedAt != nil || $0.isKnownSkipped }.count
        let mastered = progress.filter { $0.masteryStage >= 4 || $0.isKnownSkipped }.count
        let learning = max(0, encountered - mastered)
        let dueNow = progress.filter {
            !$0.isKnownSkipped && $0.lastReviewedAt != nil && $0.nextReviewAt <= now
        }.count

        // Weighted vocabulary size & Zipf text coverage percentage
        let weightedActiveKnown = progress.reduce(0.0) { partial, p in
            if p.isKnownSkipped || p.masteryStage >= 4 { return partial + 1.0 }
            if p.masteryStage >= 2 { return partial + 0.75 }
            if p.masteryStage == 1 { return partial + 0.45 }
            if p.lastReviewedAt != nil { return partial + 0.2 }
            return partial
        }
        let effectiveKnown = Double(placementBaselineWords) + weightedActiveKnown
        guard let estimatedKnownWords = Int(exactly: effectiveKnown.rounded()) else { return nil }
        let coveragePct = textRecognitionPercent(effectiveKnownWords: effectiveKnown)

        // CEFR level combines placement test result & earned mastery
        let vocabCefr: CefrLevel
        switch estimatedKnownWords {
        case 7500...: vocabCefr = .c2
        case 5000...: vocabCefr = .c1
        case 3000...: vocabCefr = .b2
        case 1400...: vocabCefr = .b1
        case 450...: vocabCefr = .a2
        case 120...: vocabCefr = .a1
        default: vocabCefr = .a0
        }
        let cefrLevel = max(placementLevel ?? .a0, vocabCefr)

        // Distribute estimated/active known counts cleanly across frequency tiers
        var remainingCredit = estimatedKnownWords
        let t90Known = min(lexiconStats.tier90Count, remainingCredit)
        remainingCredit = max(0, remainingCredit - t90Known)
        let t80Known = min(lexiconStats.tier80Count, remainingCredit)
        remainingCredit = max(0, remainingCredit - t80Known)
        let t70Known = min(lexiconStats.tier70Count, remainingCredit)
        remainingCredit = max(0, remainingCredit - t70Known)
        let tOtherKnown = min(lexiconStats.tierOtherCount, remainingCredit)

        let tiers = [
            FrequencyTierProgress(id: "t90", label: AppLanguage.localized( "Core Survival (90–100)"), knownCount: t90Known, totalCount: lexiconStats.tier90Count),
            FrequencyTierProgress(id: "t80", label: AppLanguage.localized( "Everyday (80–89)"), knownCount: t80Known, totalCount: lexiconStats.tier80Count),
            FrequencyTierProgress(id: "t70", label: AppLanguage.localized( "Conversational (70–79)"), knownCount: t70Known, totalCount: lexiconStats.tier70Count),
            FrequencyTierProgress(id: "t40", label: AppLanguage.localized( "Advanced (40–69)"), knownCount: tOtherKnown, totalCount: lexiconStats.tierOtherCount),
        ]

        // Last 7 days activity chart
        let logByKey = aggregate.byKey
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = calendar
        dayFormatter.dateFormat = "E"
        let recent7: [DailyActivityPoint] = (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let key = dateKey(for: day, calendar: calendar)
            let log = logByKey[key]
            let reviewed = log?.wordsReviewed ?? 0
            return DailyActivityPoint(
                dateKey: key,
                shortLabel: String(dayFormatter.string(from: day).prefix(2)),
                wordsReviewed: reviewed,
                studySeconds: log?.studySeconds ?? 0,
                metGoal: reviewed >= max(1, dailyGoal)
            )
        }

        let badges = [
            AchievementBadge(
                id: "first_word",
                title: AppLanguage.localized( "First Step"),
                subtitle: AppLanguage.localized( "Learn your first word"),
                systemImage: "sparkles",
                unlocked: encountered >= 1
            ),
            AchievementBadge(
                id: "ten_words",
                title: AppLanguage.localized( "10 Words"),
                subtitle: AppLanguage.localized( "Practice 10 different words"),
                systemImage: "leaf.fill",
                unlocked: encountered >= 10
            ),
            AchievementBadge(
                id: "streak_3",
                title: AppLanguage.localized( "3-Day Streak"),
                subtitle: AppLanguage.localized( "Study 3 days in a row"),
                systemImage: "flame.fill",
                unlocked: longestStreak >= 3
            ),
            AchievementBadge(
                id: "streak_7",
                title: AppLanguage.localized( "Weekly Habit"),
                subtitle: AppLanguage.localized( "Study 7 days in a row"),
                systemImage: "calendar.badge.checkmark",
                unlocked: longestStreak >= 7
            ),
            AchievementBadge(
                id: "master_25",
                title: AppLanguage.localized( "Word Master"),
                subtitle: AppLanguage.localized( "Master 25 Tajik words"),
                systemImage: "crown.fill",
                unlocked: mastered >= 25
            ),
            AchievementBadge(
                id: "reviews_100",
                title: AppLanguage.localized( "Dedicated"),
                subtitle: AppLanguage.localized( "Complete 100 word reviews"),
                systemImage: "bolt.fill",
                unlocked: totalReviews >= 100
            ),
        ]

        return GamificationSummary(
            totalXp: totalXp,
            level: level,
            levelTitle: levelTitle,
            xpInCurrentLevel: xpInCurrentLevel,
            xpForNextLevel: levelStep,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            activeDaysCount: activeDays.count,
            totalStudySeconds: totalStudySeconds,
            totalReviews: totalReviews,
            overallAccuracyPercent: accuracyPct,
            todayReviewed: todayReviewed,
            todayLearned: todayLearned,
            dailyGoal: max(1, dailyGoal),
            encounteredCount: encountered,
            learningCount: learning,
            masteredCount: mastered,
            dueNowCount: dueNow,
            estimatedKnownWords: estimatedKnownWords,
            textRecognitionPercent: coveragePct,
            cefrLevel: cefrLevel,
            totalLexiconCount: lexiconStats.totalTajik,
            tierBreakdown: tiers,
            recent7Days: recent7,
            badges: badges
        )
    }
}
