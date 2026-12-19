import Foundation

enum BotDifficulty: String, CaseIterable, Identifiable, Sendable {
    case easy, medium, hard
    var id: String { rawValue }
    var label: String {
        switch self {
        case .easy: return "Easy"
        case .medium: return "Medium"
        case .hard: return "Hard"
        }
    }
    var thinkRangeSeconds: ClosedRange<Double> {
        switch self {
        case .easy: return 1.4...2.2
        case .medium: return 0.95...1.65
        case .hard: return 0.65...1.25
        }
    }
}

final class OfflinePracticeBotEngine: @unchecked Sendable {
    private let engine: DuelWordEngine

    init(engine: DuelWordEngine) {
        self.engine = engine
    }

    func pickOpeningWord(
        lang: String,
        difficulty: BotDifficulty = .medium,
        topicFilter: String = ""
    ) -> DuelLexiconEntry? {
        let starters = lang == "ru"
            ? ["а", "б", "в", "г", "д", "к", "м", "н", "о", "п", "р", "с", "т"]
            : ["a", "b", "c", "d", "e", "f", "g", "h", "l", "m", "n", "p", "r", "s", "t"]
        let letter = starters.randomElement() ?? "a"
        func opening(startingWith start: String) -> DuelLexiconEntry? {
            pickReply(
                lang: lang,
                requiredLetter: start,
                usedLemmaIds: [],
                difficulty: difficulty,
                minLength: 3,
                topicFilter: topicFilter
            )
        }

        if let first = opening(startingWith: letter) { return first }
        let filter = topicFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if filter.isEmpty || filter == "all" {
            // Keep the existing fallback for an unscoped practice match.
            return engine.allEntries(lang: lang).first
        }

        let remaining = engine.remainingCountByLetter(
            lang: lang,
            usedLemmaIds: [],
            minLength: 3,
            topicFilter: topicFilter
        )
        let eligible = remaining.filter { $0.key != letter && $0.value > 0 }.keys.shuffled()
        for start in eligible {
            if let candidate = opening(startingWith: start) { return candidate }
        }
        return nil
    }

    func pickReply(
        lang: String,
        requiredLetter: String,
        usedLemmaIds: Set<Int64>,
        difficulty: BotDifficulty = .medium,
        minLength: Int = 2,
        topicFilter: String = ""
    ) -> DuelLexiconEntry? {
        let candidates = engine.candidatesForLetter(
            lang: lang,
            startLetter: requiredLetter,
            usedLemmaIds: usedLemmaIds,
            minLength: minLength,
            topicFilter: topicFilter
        )
        guard !candidates.isEmpty else { return nil }

        let sorted = candidates.sorted { $0.frequency > $1.frequency }
        let sliceCount: Int
        switch difficulty {
        case .easy: sliceCount = max(1, Int(Double(sorted.count) * 0.35))
        case .medium: sliceCount = max(1, Int(Double(sorted.count) * 0.70))
        case .hard: sliceCount = sorted.count
        }
        let window = Array(sorted.prefix(sliceCount).prefix(24))
        return window.randomElement()
    }
}
