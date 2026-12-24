import Foundation

enum BotDifficulty: String, CaseIterable, Identifiable, Sendable {
    case easy, medium, hard, expert
    var id: String { rawValue }
    var label: String {
        switch self {
        case .easy: return AppLanguage.localized("Easy")
        case .medium: return AppLanguage.localized("Medium")
        case .hard: return AppLanguage.localized("Hard")
        case .expert: return AppLanguage.localized("Expert")
        }
    }

    var name: String {
        switch self {
        case .easy: AppLanguage.localized("Turtle")
        case .medium: AppLanguage.localized("Fox")
        case .hard: AppLanguage.localized("Eagle")
        case .expert: AppLanguage.localized("Dragon")
        }
    }

    var preferredLength: ClosedRange<Int> {
        switch self {
        case .easy: 4...7
        case .medium: 5...9
        case .hard: 6...11
        case .expert: 7...12
        }
    }

    // A player can draw a blank, especially on a scarce letter or late in a chain.
    func missChance(turn: Int, choices: Int) -> Double {
        guard choices > 0 else { return 1 }
        guard turn >= 3 else { return 0 }
        let base: Double = switch self {
        case .easy: 0.15
        case .medium: 0.075
        case .hard: 0.035
        case .expert: 0.018
        }
        return base + (choices < 8 ? 0.12 : 0) + min(0.10, Double(max(0, turn - 7)) * 0.01)
    }

    func delay(letters: Int, choices: Int, hesitation: Double) -> Double {
        let base: Double = switch self {
        case .easy: 2.1
        case .medium: 1.4
        case .hard: 0.9
        case .expert: 0.8
        }
        let typing = 0.32 * Double(letters)
        let recall = (choices < 8 ? 1.6 : 0) + 5 * hesitation * hesitation
        return min(13, base + typing + recall)
    }
}

struct BotTurn: Sendable {
    let word: DuelLexiconEntry?
    let delay: TimeInterval
    let exhausted: Bool
}

final class OfflinePracticeBotEngine: Sendable {
    private let engine: DuelWordEngine

    init(engine: DuelWordEngine) {
        self.engine = engine
    }

    func pickOpeningWord(
        lang: String,
        difficulty: BotDifficulty = .medium,
        topicFilter: String = ""
    ) -> DuelLexiconEntry? {
        let letters = engine.remainingCountByLetter(lang: lang, usedLemmaIds: [], minLength: 3, topicFilter: topicFilter)
        guard let letter = letters.filter({ $0.value > 0 }).keys.randomElement() else { return nil }
        return pickReply(lang: lang, requiredLetter: letter, usedLemmaIds: [], difficulty: difficulty,
                         minLength: 3, topicFilter: topicFilter)
    }

    private func choose(_ words: [DuelLexiconEntry], difficulty: BotDifficulty) -> DuelLexiconEntry? {
        guard !words.isEmpty else { return nil }
        let length = Int.random(in: difficulty.preferredLength)
        let preferred = words.filter { abs($0.norm.count - length) <= 1 }
        let pool = preferred.isEmpty ? words : preferred
        // Sample a few possibilities. Beginners lean more heavily on familiar words.
        guard var best = pool.randomElement() else { return nil }
        let draws = difficulty == .easy ? 12 : (difficulty == .medium ? 6 : 3)
        for _ in 1..<draws {
            if let candidate = pool.randomElement(), candidate.frequency > best.frequency {
                best = candidate
            }
        }
        return best
    }

    func pickReply(
        lang: String, requiredLetter: String, usedLemmaIds: Set<Int64>,
        difficulty: BotDifficulty = .medium, minLength: Int = 2, topicFilter: String = ""
    ) -> DuelLexiconEntry? {
        choose(engine.candidatesForLetter(lang: lang, startLetter: requiredLetter, usedLemmaIds: usedLemmaIds,
                                          minLength: minLength, topicFilter: topicFilter), difficulty: difficulty)
    }

    func planTurn(
        lang: String, requiredLetter: String, usedLemmaIds: Set<Int64>, difficulty: BotDifficulty,
        minLength: Int, topicFilter: String, turn: Int,
        recallRoll: Double = .random(in: 0..<1), hesitation: Double = .random(in: 0...1)
    ) -> BotTurn {
        let words = engine.candidatesForLetter(lang: lang, startLetter: requiredLetter,
                                               usedLemmaIds: usedLemmaIds, minLength: minLength,
                                               topicFilter: topicFilter)
        if recallRoll < difficulty.missChance(turn: turn, choices: words.count) {
            return BotTurn(word: nil, delay: 6 + 6 * hesitation, exhausted: words.isEmpty)
        }
        var reply = choose(words, difficulty: difficulty)
        if difficulty == .expert {
            // Dragon compares a handful of legal options and sometimes leaves a harder letter.
            let counts = engine.remainingCountByLetter(
                lang: lang, usedLemmaIds: usedLemmaIds, minLength: minLength, topicFilter: topicFilter
            )
            func choicesAfter(_ entry: DuelLexiconEntry) -> Int {
                let count = counts[entry.next, default: 0] - (entry.start == entry.next ? 1 : 0)
                return count > 0 ? count : .max
            }
            for _ in 0..<3 {
                if let other = choose(words, difficulty: difficulty),
                   choicesAfter(other) < (reply.map(choicesAfter) ?? .max) {
                    reply = other
                }
            }
        }
        let delay = difficulty.delay(letters: reply?.norm.count ?? 0, choices: words.count, hesitation: hesitation)
        return BotTurn(word: reply, delay: delay, exhausted: words.isEmpty)
    }
}
