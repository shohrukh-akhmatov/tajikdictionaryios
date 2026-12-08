import Foundation

/// Weekly challenge domain model and deterministic algorithms.
///
/// This file is the Swift implementation of `shared/spec/WEEKLY_CHALLENGES.md` v1 and must stay
/// bit-identical with the Android implementation. Everything here is pure and offline:
///
/// - all 64-bit math is unsigned (`UInt64`) with wrapping operators;
/// - no floating point where the spec says integer;
/// - no locale-dependent formatting, no `Random`, no clock reads (a `Calendar` only extracts the
///   local civil `(year, month, day)` of a `Date`).
///
/// The spec is normative; comments cite the relevant section numbers.

// MARK: - Public model

enum WeeklyMedal: String, CaseIterable, Sendable {
    case none
    case bronze
    case silver
    case gold
    case diamond
}

/// The 12-week rotating theme list from spec §1.1 (order is part of the contract).
enum WeeklyTheme: String, CaseIterable, Sendable {
    case core
    case food
    case verbs
    case travel
    case family
    case home
    case nature
    case time
    case animals
    case body
    case education
    case adjectives

    /// The literal `entries.topic` filter value, or `nil` for the unfiltered Core Survival Mix.
    var topic: String? {
        self == .core ? nil : rawValue
    }

    /// `floorMod(weekIndex, 12)` per spec §1.1. Negative indexes wrap (old dates).
    static func fromThemeIndex(_ index: Int) -> WeeklyTheme {
        let all = WeeklyTheme.allCases
        return all[WeekDateMath.floorMod(index, all.count)]
    }

    /// Maps a dictionary `entries.topic` value (or `nil` / "Core Survival Mix") back to a theme.
    static func fromTopic(_ topic: String?) -> WeeklyTheme {
        guard let raw = topic?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .core
        }
        let lowered = raw.lowercased()
        if lowered == "core" || lowered == "core survival mix" {
            return .core
        }
        return WeeklyTheme(rawValue: lowered) ?? .core
    }
}

/// One ISO week of the challenge rotation (spec §1).
struct WeeklyWeek: Equatable, Sendable {
    let key: String
    let isoYear: Int
    let isoWeek: Int
    let index: Int
    let theme: WeeklyTheme
}

/// A candidate row of the eligible pool (spec §2.1): entry id plus its curriculum rank column.
struct WeeklyDeckCandidate: Equatable, Sendable {
    let id: Int64
    let rank: Int
}

/// First-attempt outcome of a deck word (spec §3).
enum WeeklyOutcome: Sendable, Equatable {
    case exact
    case nearMiss
    case wrong
}

/// First evaluation of a deck word: outcome plus time until that evaluation.
struct WeeklyWordResult: Sendable {
    let outcome: WeeklyOutcome
    let elapsedMs: Int

    init(outcome: WeeklyOutcome, elapsedMs: Int) {
        self.outcome = outcome
        self.elapsedMs = elapsedMs
    }
}

/// Scored weekly sprint (spec §3.2). `score` is always clamped to `0...1000`.
struct WeeklyScore: Equatable, Sendable {
    let score: Int
    let accuracy: Int
    let medal: WeeklyMedal
    let wordPoints: [Int]
    let rawTotal: Int
}

enum ChallengeCodeMode: Int, Sendable {
    case tjRu = 0
    case tjEn = 1
    case kidTjRu = 2
    case kidTjEn = 3

    var isKid: Bool { self == .kidTjRu || self == .kidTjEn }
}

enum ChallengeCodePlatform: Int, Sendable {
    case ios = 0
    case android = 1
}

/// Payload of a Challenge Code v1 (spec §6.1).
struct ChallengeCodeData: Equatable, Sendable {
    let weekIndex: Int
    let mode: ChallengeCodeMode
    let platform: ChallengeCodePlatform
    let score: Int
    let accuracy: Int
    let streakDays: Int
    let avatarIndex: Int
    let weeklyXp: Int
    let senderTag: Int
    let name: String

    init(
        weekIndex: Int,
        mode: ChallengeCodeMode,
        platform: ChallengeCodePlatform,
        score: Int,
        accuracy: Int,
        streakDays: Int,
        avatarIndex: Int,
        weeklyXp: Int,
        senderTag: Int,
        name: String
    ) {
        self.weekIndex = weekIndex
        self.mode = mode
        self.platform = platform
        self.score = score
        self.accuracy = accuracy
        self.streakDays = streakDays
        self.avatarIndex = avatarIndex
        self.weeklyXp = weeklyXp
        self.senderTag = senderTag
        self.name = name
    }
}

enum ChallengeCodeResult: Sendable, Equatable {
    case success(ChallengeCodeData)
    case failure(String)
}

/// Offline weekly quests (spec §4).
enum WeeklyQuestKind: String, Sendable {
    case sprint
    case explorer
    case habit
}

// MARK: - PRNG

/// SplitMix64 (spec §2.3). The seed IS the initial state; `next()` advances it once.
final class SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - Civil date helpers (spec §1)

/// Howard Hinnant civil-date arithmetic. Deliberately independent of `Calendar` week numbering.
private enum WeekDateMath {
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        precondition(b != 0)
        let q = a / b
        let r = a % b
        if r != 0 && ((r < 0) != (b < 0)) {
            return q - 1
        }
        return q
    }

    static func floorMod(_ a: Int, _ b: Int) -> Int {
        let r = a % b
        return r < 0 ? r + (b < 0 ? -b : b) : r
    }

    /// Days since 1970-01-01 for a proleptic Gregorian civil date.
    static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        var y = year
        if month <= 2 { y -= 1 }
        let era = floorDiv(y, 400)
        let yoe = y - era * 400
        let mp = month > 2 ? month - 3 : month + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Inverse of `daysFromCivil`.
    static func civilFromDays(_ z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468
        let era = floorDiv(z, 146_097)
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }
}

// MARK: - Codec helpers (spec §6)

private struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private(set) var bitCount = 0

    mutating func write(_ value: UInt64, bits: Int) {
        guard bits > 0 else { return }
        var shift = bits - 1
        while shift >= 0 {
            let bit = (value >> UInt64(shift)) & 1
            appendBit(bit == 1)
            shift -= 1
        }
    }

    mutating func write(bytes newBytes: [UInt8]) {
        for byte in newBytes {
            write(UInt64(byte), bits: 8)
        }
    }

    private mutating func appendBit(_ one: Bool) {
        if bitCount & 7 == 0 {
            bytes.append(0)
        }
        if one {
            bytes[bytes.count - 1] |= UInt8(0x80 >> (bitCount & 7))
        }
        bitCount += 1
    }
}

private struct BitReader {
    let bytes: [UInt8]
    private(set) var bitPosition = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remainingBits: Int {
        bytes.count * 8 - bitPosition
    }

    mutating func read(_ bits: Int) -> UInt64? {
        guard bits >= 0, remainingBits >= bits else { return nil }
        var value: UInt64 = 0
        var i = 0
        while i < bits {
            let byteIndex = bitPosition >> 3
            let offset = 7 - (bitPosition & 7)
            let bit = (bytes[byteIndex] >> offset) & 1
            value = (value << 1) | UInt64(bit)
            bitPosition += 1
            i += 1
        }
        return value
    }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
        guard count >= 0, remainingBits >= count * 8 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(count)
        var i = 0
        while i < count {
            guard let byte = read(8) else { return nil }
            out.append(UInt8(truncatingIfNeeded: byte))
            i += 1
        }
        return out
    }

    /// Spec §6.3 step 5: all unused trailing payload bits must be zero (canonical form).
    mutating func trailingBitsAreZero() -> Bool {
        while remainingBits > 0 {
            if read(1) != 0 {
                return false
            }
        }
        return true
    }
}

// MARK: - Engine

enum WeeklyChallengeEngine {
    // MARK: Shared constants (spec §2.2, §5.3)

    private static let tierHighMaxRank = 1500
    private static let tierMediumMaxRank = 3500

    private static let adultQuotas = [4, 4, 2]
    private static let kidQuotas = [3, 2, 1]
    private static let adultWordCount = 10
    private static let kidWordCount = 6

    /// Must match `FALLBACK_EN_DISTRACTORS` / `FALLBACK_RU_DISTRACTORS` in `WordGameEngine` (spec §5.3).
    static let fallbackEnDistractors = ["water", "house", "book", "time", "school", "friend"]
    static let fallbackRuDistractors = ["вода", "дом", "книга", "время", "школа", "друг"]
    static let builtInEnDistractors = ["water", "house", "book", "time", "school", "friend"]
    static let builtInRuDistractors = ["вода", "дом", "книга", "время", "школа", "друг"]

    private static let crockfordAlphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    private static let codePrefix = "TJ1-"
    private static let codeSalt = "TJCHAL1"
    private static let maxNameBytes = 12

    // MARK: Week keys (spec §1)

    /// ISO week, global week index and rotating theme for a local civil date.
    static func weekInfo(year: Int, month: Int, day: Int) -> WeeklyWeek {
        let epochDays = WeekDateMath.daysFromCivil(year, month, day)
        let monday0 = WeekDateMath.floorMod(epochDays + 3, 7) // 0 = Monday … 6 = Sunday
        let thursday = epochDays - monday0 + 3
        let isoYear = WeekDateMath.civilFromDays(thursday).year
        let jan4 = WeekDateMath.daysFromCivil(isoYear, 1, 4)
        let jan4Weekday = WeekDateMath.floorMod(jan4 + 3, 7)
        let week1Monday = jan4 - jan4Weekday
        let monday = epochDays - monday0
        let isoWeek = (monday - week1Monday) / 7 + 1
        let weekIndex = (monday - WeekDateMath.daysFromCivil(2025, 12, 29)) / 7
        let theme = WeeklyTheme.fromThemeIndex(weekIndex)
        let key = "\(isoYear)-W\(padded(isoWeek, width: 2))"
        return WeeklyWeek(key: key, isoYear: isoYear, isoWeek: isoWeek, index: weekIndex, theme: theme)
    }

    /// Week for a `YYYY-MM-DD` local date key (spec §3/§4 logs). Returns `nil` for malformed keys.
    static func week(forDateKey dateKey: String) -> WeeklyWeek? {
        let trimmed = dateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else {
            return nil
        }
        return weekInfo(year: year, month: month, day: day)
    }

    /// Week for the local civil date of `date` (the calendar is only used to extract y/m/d).
    static func week(for date: Date, calendar: Calendar = .current) -> WeeklyWeek {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return weekInfo(year: components.year ?? 2026, month: components.month ?? 1, day: components.day ?? 1)
    }

    private static func padded(_ value: Int, width: Int) -> String {
        var text = String(value)
        while text.count < width {
            text = "0" + text
        }
        return text
    }

    // MARK: Hashing & seeding (spec §2.3)

    /// FNV-1a-64 over the UTF-8 bytes of `text`.
    static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }

    /// `"TJ-WEEKLY|<weekKey>|<partner>|<1 if kid else 0>"` hashed with FNV-1a-64.
    static func deckSeed(weekKey: String, partner: String, isKid: Bool) -> UInt64 {
        fnv1a64("TJ-WEEKLY|\(weekKey)|\(partner)|\(isKid ? 1 : 0)")
    }

    // MARK: Deck selection (spec §2.4)

    /// Deterministic deck ids (play order) for the week's eligible pool.
    static func selectDeck(
        pool: [WeeklyDeckCandidate],
        weekKey: String,
        partner: String,
        isKid: Bool
    ) -> [Int64] {
        let quotas = isKid ? kidQuotas : adultQuotas
        let total = isKid ? kidWordCount : adultWordCount
        let prng = SplitMix64(seed: deckSeed(weekKey: weekKey, partner: partner, isKid: isKid))

        var tiers: [[WeeklyDeckCandidate]] = [[], [], []]
        for row in pool {
            tiers[tierIndex(forRank: row.rank)].append(row)
        }

        var picks: [WeeklyDeckCandidate] = []
        var leftovers: [[WeeklyDeckCandidate]] = [[], [], []]
        for tier in 0..<3 {
            let shuffled = fisherYates(tiers[tier], prng: prng)
            let take = min(quotas[tier], shuffled.count)
            picks.append(contentsOf: shuffled[0..<take])
            leftovers[tier] = Array(shuffled[take...])
        }

        var shortage = total - picks.count
        for tier in 0..<3 {
            if shortage <= 0 { break }
            let take = min(shortage, leftovers[tier].count)
            picks.append(contentsOf: leftovers[tier][0..<take])
            shortage -= take
        }

        return fisherYates(picks, prng: prng).map(\.id)
    }

    private static func tierIndex(forRank rank: Int) -> Int {
        if rank <= tierHighMaxRank { return 0 }
        if rank <= tierMediumMaxRank { return 1 }
        return 2
    }

    /// Fisher-Yates using `next() mod (i + 1)`; same algorithm for decks and tiles.
    private static func fisherYates<T>(_ list: [T], prng: SplitMix64) -> [T] {
        var array = list
        guard array.count > 1 else { return array }
        var i = array.count - 1
        while i >= 1 {
            let bound = UInt64(i + 1)
            let j = Int(prng.next() % bound)
            array.swapAt(i, j)
            i -= 1
        }
        return array
    }

    // MARK: Scoring (spec §3)

    /// Integer-only weekly scoring; a word's points depend only on its first evaluation.
    static func scoreWords(_ results: [WeeklyWordResult], isKid: Bool) -> WeeklyScore {
        var combo = 0
        var points: [Int] = []
        points.reserveCapacity(results.count)
        var rawTotal = 0
        var firstTryCorrect = 0

        for result in results {
            switch result.outcome {
            case .exact, .nearMiss:
                combo += 1
                if combo > 5 { combo = 5 }
            case .wrong:
                combo = 0
            }

            let wordPoints: Int
            switch result.outcome {
            case .wrong:
                wordPoints = 0
            case .exact, .nearMiss:
                firstTryCorrect += 1
                let base = result.outcome == .exact ? 70 : 50
                let elapsed = max(0, result.elapsedMs)
                let speed: Int
                if elapsed <= 3000 {
                    speed = 20
                } else if elapsed < 12_000 {
                    speed = 20 * (12_000 - elapsed) / 9000
                } else {
                    speed = 0
                }
                wordPoints = base + speed + 2 * combo
            }
            points.append(wordPoints)
            rawTotal += wordPoints
        }

        let count = results.count
        let scaled = isKid ? (rawTotal * 1000 + 300) / 600 : rawTotal
        let score = min(1000, max(0, scaled))
        let accuracy = count > 0 ? (100 * firstTryCorrect + count / 2) / count : 0
        let medal = medal(score: score, accuracy: accuracy)
        return WeeklyScore(
            score: score,
            accuracy: accuracy,
            medal: medal,
            wordPoints: points,
            rawTotal: rawTotal
        )
    }

    /// Medal thresholds, in strict order (spec §3.2).
    static func medal(score: Int, accuracy: Int) -> WeeklyMedal {
        if score >= 950 && accuracy == 100 { return .diamond }
        if score >= 850 { return .gold }
        if score >= 650 { return .silver }
        if score >= 400 { return .bronze }
        return .none
    }

    // MARK: Deterministic choices (spec §5.1)

    /// Deterministic 4-choice list: `correctTarget` is placed at `cardId mod 4`.
    static func deterministicChoices(
        cardId: Int64,
        cardPos: String?,
        cardFrequency: Int,
        correctTarget: String,
        pool: [WordCardCandidate],
        fallback: [String],
        builtIn: [String]
    ) -> [String] {
        var seen = Set<String>()
        seen.insert(correctTarget.lowercased())
        var candidates: [String] = []

        func appendCandidate(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            candidates.append(trimmed)
        }

        func target(of row: WordCardCandidate) -> String {
            let primary = WordGameEngine.primaryTargetWord(row.preview)
            return primary.isEmpty ? row.headword : primary
        }

        func distance(_ row: WordCardCandidate) -> Int {
            abs(row.frequency - cardFrequency)
        }

        func ordered(_ rows: [WordCardCandidate]) -> [WordCardCandidate] {
            rows.sorted { lhs, rhs in
                let dl = distance(lhs)
                let dr = distance(rhs)
                if dl != dr { return dl < dr }
                return lhs.entryId < rhs.entryId
            }
        }

        let samePos = ordered(
            pool.filter { $0.entryId != cardId && $0.pos?.rawValue == cardPos }
        )
        for row in samePos where candidates.count < 3 {
            appendCandidate(target(of: row))
        }

        if candidates.count < 3 {
            let rest = ordered(pool.filter { $0.entryId != cardId })
            for row in rest where candidates.count < 3 {
                appendCandidate(target(of: row))
            }
        }

        if candidates.count < 3 {
            for word in fallback where candidates.count < 3 {
                appendCandidate(word)
            }
        }

        if candidates.count < 3 {
            for word in builtIn where candidates.count < 3 {
                appendCandidate(word)
            }
        }

        let options = [correctTarget] + candidates
        var reordered = Array(options.dropFirst())
        let desiredIndex = Int((cardId % 4 + 4) % 4)
        reordered.insert(correctTarget, at: min(desiredIndex, reordered.count))
        return reordered
    }

    /// Fallback distractor list for the learner's partner language (spec §5.3).
    private static func partnerFallbackDistractors(_ partner: String) -> [String] {
        partner.lowercased() == "ru" ? fallbackRuDistractors : fallbackEnDistractors
    }

    /// Built-in distractor list for the learner's partner language (spec §5.3).
    private static func partnerBuiltInDistractors(_ partner: String) -> [String] {
        partner.lowercased() == "ru" ? builtInRuDistractors : builtInEnDistractors
    }

    // MARK: Deterministic tiles (spec §5.2)

    /// Consecutive chunks of `target`, deterministically shuffled (and reversed when unchanged).
    static func deterministicTiles(target: String, weekKey: String, cardId: Int64) -> [String] {
        let characters = Array(target.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !characters.isEmpty else { return [] }

        let chunkSize = characters.count <= 6 ? 1 : 2
        var tiles: [String] = []
        var index = 0
        while index < characters.count {
            let end = min(characters.count, index + chunkSize)
            tiles.append(String(characters[index..<end]))
            index = end
        }
        guard tiles.count > 1 else { return tiles }

        let prng = SplitMix64(seed: fnv1a64("TJ-TILE|\(weekKey)|\(cardId)"))
        var shuffled = fisherYates(tiles, prng: prng)
        if shuffled == tiles {
            shuffled.reverse()
        }
        return shuffled
    }

    // MARK: Deterministic round items (spec §5)

    /// Builds the quiz items with `WordGameEngine.makeRoundItems` and then replaces `choices` and
    /// `tiles` with the deterministic weekly versions. Everything else is left untouched.
    ///
    /// `partner` is the learner's study partner language (`"ru"` or `"en"`, spec §5.3) and selects the
    /// matching fallback / built-in distractor list. It defaults to `"en"` but callers should pass the
    /// profile's study mode.
    static func deterministicRoundItems(
        selected: [WordCardCandidate],
        distractorPool: [WordCardCandidate],
        progressById: [Int64: WordProgressSnapshot],
        weekKey: String,
        isKid: Bool,
        partner: String = "en"
    ) -> [GameRoundItem] {
        let fallbackDistractors = partnerFallbackDistractors(partner)
        let builtInDistractors = partnerBuiltInDistractors(partner)
        let baseItems = WordGameEngine.makeRoundItems(
            selected: selected,
            allPool: distractorPool,
            fallbackDistractors: fallbackDistractors,
            progressById: progressById
        )

        return baseItems.map { item in
            let card = item.card
            let primary = WordGameEngine.primaryTargetWord(card.preview)
            let correctTarget = primary.isEmpty ? card.headword : primary
            let choices = deterministicChoices(
                cardId: card.entryId,
                cardPos: card.pos?.rawValue,
                cardFrequency: card.frequency,
                correctTarget: correctTarget,
                pool: distractorPool,
                fallback: fallbackDistractors,
                builtIn: builtInDistractors
            )
            let tiles = deterministicTiles(
                target: item.buildTarget,
                weekKey: weekKey,
                cardId: card.entryId
            )
            return GameRoundItem(
                card: card,
                challengeKind: item.challengeKind,
                choices: choices,
                tiles: tiles,
                clozeSentence: item.clozeSentence,
                isNewWord: item.isNewWord,
                requiredCorrectInRound: item.requiredCorrectInRound,
                correctInRound: item.correctInRound,
                hadMistakeInRound: item.hadMistakeInRound,
                targetAnswer: item.targetAnswer,
                buildTarget: item.buildTarget,
                acceptedAnswers: item.acceptedAnswers,
                clozeTranslation: item.clozeTranslation,
                clozePrompt: item.clozePrompt,
                previewRu: item.previewRu,
                isCollocation: item.isCollocation
            )
        }
    }

    // MARK: Challenge Code v1 (spec §6)

    /// Finds the first `TJ1(?:-[0-9A-Za-z]{1,4})+` match in free text (spec §6.4).
    static func extractCode(from text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let pattern = "TJ1(?:-[0-9A-Za-z]{1,4})+"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: fullRange),
              let range = Range(match.range, in: text) else {
            return nil
        }
        return String(text[range])
    }

    /// Encodes a payload as `TJ1-XXXX-…` (spec §6.1/§6.2).
    static func encode(_ data: ChallengeCodeData) -> String {
        let nameBytes = truncatedNameBytes(data.name)

        var writer = BitWriter()
        writer.write(1, bits: 4) // version
        writer.write(masked(data.weekIndex, bits: 12), bits: 12)
        writer.write(masked(data.mode.rawValue, bits: 2), bits: 2)
        writer.write(masked(data.platform.rawValue, bits: 2), bits: 2)
        writer.write(masked(data.score, bits: 10), bits: 10)
        writer.write(masked(data.accuracy, bits: 7), bits: 7)
        writer.write(masked(data.streakDays, bits: 9), bits: 9)
        writer.write(masked(data.avatarIndex, bits: 5), bits: 5)
        writer.write(masked(data.weeklyXp, bits: 13), bits: 13)
        writer.write(masked(data.senderTag, bits: 24), bits: 24)
        writer.write(UInt64(nameBytes.count), bits: 4)
        writer.write(bytes: nameBytes)

        let payload = writer.bytes
        let crc = crc16(Array(codeSalt.utf8) + payload)
        var framed = payload
        framed.append(UInt8((crc >> 8) & 0xFF))
        framed.append(UInt8(crc & 0xFF))

        let characters = base32Encode(framed)
        var groups: [String] = []
        var index = 0
        while index < characters.count {
            let end = min(characters.count, index + 4)
            groups.append(String(characters[index..<end]))
            index = end
        }
        return codePrefix + groups.joined(separator: "-")
    }

    /// Decodes and fully validates a code, link text or message (spec §6.3).
    static func decode(_ text: String?) -> ChallengeCodeResult {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .failure("Empty challenge code")
        }
        let upper = raw.uppercased()
        guard upper.hasPrefix(codePrefix) else {
            return .failure("Missing TJ1- prefix")
        }
        var body = String(upper.dropFirst(codePrefix.count))
        body.removeAll { $0 == "-" || $0 == " " }
        guard !body.isEmpty else {
            return .failure("Empty challenge payload")
        }

        var symbols: [Int] = []
        symbols.reserveCapacity(body.count)
        for character in body {
            guard let value = crockfordValue(character) else {
                return .failure("Invalid character in challenge code")
            }
            symbols.append(value)
        }

        let totalBits = symbols.count * 5
        let padBits = totalBits % 8
        let byteCount = totalBits / 8
        guard byteCount >= 2 else {
            return .failure("Challenge code too short")
        }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteCount)
        var accumulator = 0
        var pendingBits = 0
        for value in symbols {
            accumulator = (accumulator << 5) | value
            pendingBits += 5
            if pendingBits >= 8 {
                let shift = pendingBits - 8
                bytes.append(UInt8((accumulator >> shift) & 0xFF))
                pendingBits -= 8
                if pendingBits == 0 {
                    accumulator = 0
                } else {
                    accumulator &= (1 << pendingBits) - 1
                }
            }
        }
        if padBits > 0 {
            guard (accumulator & ((1 << padBits) - 1)) == 0 else {
                return .failure("Non-zero padding bits")
            }
        }

        let payload = Array(bytes[0..<(bytes.count - 2)])
        let expectedCRC = (UInt16(bytes[bytes.count - 2]) << 8) | UInt16(bytes[bytes.count - 1])
        guard crc16(Array(codeSalt.utf8) + payload) == expectedCRC else {
            return .failure("Challenge code checksum mismatch")
        }

        var reader = BitReader(payload)
        guard let version = reader.read(4) else { return .failure("Truncated payload") }
        guard version == 1 else { return .failure("Unsupported challenge code version") }
        guard let weekIndexValue = reader.read(12),
              let modeValue = reader.read(2),
              let platformValue = reader.read(2),
              let scoreValue = reader.read(10),
              let accuracyValue = reader.read(7),
              let streakValue = reader.read(9),
              let avatarValue = reader.read(5),
              let weeklyXpValue = reader.read(13),
              let senderTagValue = reader.read(24),
              let nameLengthValue = reader.read(4) else {
            return .failure("Truncated payload")
        }
        guard let mode = ChallengeCodeMode(rawValue: Int(modeValue)) else {
            return .failure("Invalid mode")
        }
        guard let platform = ChallengeCodePlatform(rawValue: Int(platformValue)) else {
            return .failure("Invalid platform")
        }
        let score = Int(scoreValue)
        let accuracy = Int(accuracyValue)
        let nameLength = Int(nameLengthValue)
        guard nameLength <= maxNameBytes else { return .failure("Invalid name length") }
        guard score <= 1000 else { return .failure("Invalid score") }
        guard accuracy <= 100 else { return .failure("Invalid accuracy") }
        guard let nameBytes = reader.readBytes(nameLength) else {
            return .failure("Truncated name")
        }
        guard reader.trailingBitsAreZero() else {
            return .failure("Non-canonical trailing payload bits")
        }
        guard let name = String(bytes: nameBytes, encoding: .utf8) else {
            return .failure("Invalid UTF-8 name")
        }

        let data = ChallengeCodeData(
            weekIndex: Int(weekIndexValue),
            mode: mode,
            platform: platform,
            score: score,
            accuracy: accuracy,
            streakDays: Int(streakValue),
            avatarIndex: Int(avatarValue),
            weeklyXp: Int(weeklyXpValue),
            senderTag: Int(senderTagValue),
            name: name
        )
        return .success(data)
    }

    /// Display title for a medal (localized through the standard string catalog).
    static func medalTitle(_ medal: WeeklyMedal) -> String {
        switch medal {
        case .none: return AppLanguage.localized( "No medal")
        case .bronze: return AppLanguage.localized( "Bronze")
        case .silver: return AppLanguage.localized( "Silver")
        case .gold: return AppLanguage.localized( "Gold")
        case .diamond: return AppLanguage.localized( "Diamond")
        }
    }

    // MARK: Codec internals

    private static func masked(_ value: Int, bits: Int) -> UInt64 {
        let mask: UInt64 = bits >= 64 ? UInt64.max : (UInt64(1) << UInt64(bits)) &- 1
        return UInt64(bitPattern: Int64(value)) & mask
    }

    /// Spec §6.1: trim, UTF-8 encode, truncate to the longest valid UTF-8 prefix of ≤ 12 bytes.
    private static func truncatedNameBytes(_ name: String) -> [UInt8] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allBytes = Array(trimmed.utf8)
        if allBytes.count <= maxNameBytes {
            return allBytes
        }
        var length = maxNameBytes
        while length > 0 {
            if String(bytes: allBytes[0..<length], encoding: .utf8) != nil {
                return Array(allBytes[0..<length])
            }
            length -= 1
        }
        return []
    }

    private static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            var bit = 0
            while bit < 8 {
                if crc & 0x8000 != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc = crc << 1
                }
                bit += 1
            }
        }
        return crc
    }

    private static func base32Encode(_ data: [UInt8]) -> [Character] {
        let alphabet = Array(crockfordAlphabet)
        var output: [Character] = []
        output.reserveCapacity((data.count * 8 + 4) / 5)
        var accumulator: UInt32 = 0
        var bitsInAccumulator = 0
        for byte in data {
            accumulator = (accumulator << 8) | UInt32(byte)
            bitsInAccumulator += 8
            while bitsInAccumulator >= 5 {
                let shift = bitsInAccumulator - 5
                let index = Int((accumulator >> UInt32(shift)) & 0x1F)
                output.append(alphabet[index])
                bitsInAccumulator -= 5
                if bitsInAccumulator == 0 {
                    accumulator = 0
                } else {
                    accumulator &= (UInt32(1) << UInt32(bitsInAccumulator)) - 1
                }
            }
        }
        if bitsInAccumulator > 0 {
            let index = Int((accumulator << UInt32(5 - bitsInAccumulator)) & 0x1F)
            output.append(alphabet[index])
        }
        return output
    }

    private static func crockfordValue(_ character: Character) -> Int? {
        switch character {
        case "O": return 0
        case "I", "L": return 1
        default: break
        }
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return nil
        }
        for (offset, candidate) in crockfordAlphabet.unicodeScalars.enumerated() where candidate == scalar {
            return offset
        }
        return nil
    }
}
