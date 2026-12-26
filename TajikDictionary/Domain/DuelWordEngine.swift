import Foundation
import CoreFoundation

enum DuelRejectReason: String, Sendable {
    case invalidScript = "INVALID_SCRIPT"
    case tooShort = "TOO_SHORT"
    case belowMinLength = "BELOW_MIN_LENGTH"
    case wrongStartLetter = "WRONG_START_LETTER"
    case notInLexicon = "NOT_IN_LEXICON"
    case alreadyUsedLemma = "ALREADY_USED_LEMMA"
    case outOfTopic = "OUT_OF_TOPIC"
    case unsupportedLang = "UNSUPPORTED_LANG"

    var message: String {
        switch self {
        case .invalidScript: return AppLanguage.localized("Use only valid letters for this language (single word, no spaces).")
        case .tooShort: return AppLanguage.localized("Word must be at least 2 letters long.")
        case .belowMinLength: return AppLanguage.localized("Word is shorter than the current round's minimum length.")
        case .wrongStartLetter: return AppLanguage.localized("Word must start with the required letter.")
        case .notInLexicon: return AppLanguage.localized("Word was not found in the duel lexicon.")
        case .alreadyUsedLemma: return AppLanguage.localized("This word (or its root form) was already used in this duel.")
        case .outOfTopic: return AppLanguage.localized("Word does not match the active topic/exam filter.")
        case .unsupportedLang: return AppLanguage.localized("Unsupported duel language.")
        }
    }
}

struct LetterAnalysis: Sendable {
    let valid: Bool
    let reason: DuelRejectReason?
    let norm: String
    let start: String
    let next: String
}

struct DuelLexiconEntry: Sendable, Identifiable {
    let id: Int64
    let norm: String
    let start: String
    let next: String
    let frequency: Int
    let pos: String
    let topic: String
    let examTag: String
    let display: String
}

struct DuelInflectionTarget: Sendable {
    let form: String
    let lemmaEntryId: Int64
    let next: String
    let formId: String
}

enum DuelValidationResult: Sendable {
    case accepted(
        normWord: String,
        displayWord: String,
        lemmaEntryId: Int64,
        nextLetter: String,
        isInflectedForm: Bool,
        pos: String,
        frequency: Int,
        usedFallbackLetter: Bool
    )
    case rejected(reason: DuelRejectReason, expectedLetter: String, minLength: Int)
}

/// Candidate word-wire adapter. Production admission is deliberately not mounted.
/// The verified room must explicitly negotiate en-word-v2 before this contract
/// is used. It carries only the approved canonical spelling, never drafts or IDs.
enum DuelWordV2Wire {
    static let protocolName = "en-word-v2"
    static let maximumWordBytes = 64

    static func isCanonicalWord(_ word: String) -> Bool {
        (2...maximumWordBytes).contains(word.utf8.count) &&
            word.utf8.allSatisfy { (97...122).contains(Int($0)) }
    }

    private static func admitted(engine: DuelWordEngine, protocolName: String,
                                 language: String, lexiconVersion: String) -> Bool {
        protocolName == Self.protocolName && language == "en" &&
            asciiIdentifier(lexiconVersion, allowsDot: true) && lexiconVersion.utf8.elementsEqual(engine.lexiconVersion.utf8) &&
            engine.supportsLanguage("en") && engine.wordV2PackageUnambiguous
    }

    static func asciiIdentifier(_ value: String, allowsDot: Bool) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains(Int($0)) || (97...122).contains(Int($0)) ||
                (48...57).contains(Int($0)) || $0 == 45 || $0 == 95 || $0 == 58 || (allowsDot && $0 == 46)
        }
    }

    static func canonicalGeneration(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36, bytes[14] == 52, [56, 57, 97, 98].contains(Int(bytes[19])) else { return false }
        return UUID(uuidString: value).map { $0.uuidString.lowercased().utf8.elementsEqual(bytes) } == true
    }

    /// Call only with current authenticated room/turn evidence. This helper
    /// intentionally has no transport, fallback, account or network side effect.
    static func request(engine: DuelWordEngine, negotiatedProtocol: String,
                        language: String, lexiconVersion: String,
                        matchId: String, generation: String, expectedTurnSeq: Int, opId: String,
                        originalCommittedInput: String, requiredLetter: String,
                        usedLemmaIds: Set<Int64>, minLength: Int, topicFilter: String = "",
                        revokedFormIds: Set<String>?) -> [String: Any]? {
        guard admitted(engine: engine, protocolName: negotiatedProtocol,
                       language: language, lexiconVersion: lexiconVersion),
              asciiIdentifier(matchId, allowsDot: false), canonicalGeneration(generation),
              (0...65_536).contains(expectedTurnSeq),
              asciiIdentifier(opId, allowsDot: true),
              (2...maximumWordBytes).contains(originalCommittedInput.utf8.count),
              originalCommittedInput.utf8.allSatisfy({
                  (65...90).contains(Int($0)) || (97...122).contains(Int($0))
              }),
              let accepted = engine.validatePinnedWordV2(
                word: originalCommittedInput.lowercased(), requiredLetter: requiredLetter,
                usedLemmaIds: usedLemmaIds, minLength: minLength, topicFilter: topicFilter,
                revokedFormIds: revokedFormIds),
              case .accepted(let norm, _, let lemma, _, _, _, _, _) = accepted,
              lemma > 0, isCanonicalWord(norm)
        else { return nil }
        return [
            "matchId": matchId, "generation": generation,
            "expectedTurnSeq": expectedTurnSeq, "opId": opId,
            "lexiconVersion": lexiconVersion, "wordProtocol": Self.protocolName, "word": norm
        ]
    }

    /// A projected word is never display-ready: check exact protocol, membership,
    /// sequence's previous chain rules, and independently recover local lemma ID.
    /// The caller owns authenticated event/room sequencing and revocation proof.
    static func verifyProjection(engine: DuelWordEngine, negotiatedProtocol: String,
                                 language: String, lexiconVersion: String,
                                 payload: [String: Any], expectedGeneration: String,
                                 expectedRevision: Int64, expectedSeq: Int, expectedMoverSlot: Int,
                                 requiredLetter: String, claimedNextLetter: String, usedLemmaIds: Set<Int64>,
                                 minLength: Int, topicFilter: String = "",
                                 revokedFormIds: Set<String>?) -> DuelValidationResult? {
        func exactInteger(_ value: Any?) -> Int64? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            let v = n.doubleValue
            guard v.isFinite, v >= 0, v <= 9_007_199_254_740_991,
                  v.rounded(.towardZero) == v else { return nil }
            return Int64(v)
        }
        guard admitted(engine: engine, protocolName: negotiatedProtocol,
                       language: language, lexiconVersion: lexiconVersion),
              Set(payload.keys) == Set(["g", "r", "n", "p", "s", "op", "ts", "wordProtocol", "word"]),
              payload["wordProtocol"] as? String == Self.protocolName,
              canonicalGeneration(expectedGeneration),
              let generation = payload["g"] as? String, generation.utf8.elementsEqual(expectedGeneration.utf8),
              (1...65_536).contains(expectedSeq), expectedRevision > Int64(expectedSeq),
              (1...2).contains(expectedMoverSlot),
              exactInteger(payload["r"]) == expectedRevision,
              exactInteger(payload["s"]) == Int64(expectedSeq),
              exactInteger(payload["p"]) == Int64(expectedMoverSlot),
              let op = payload["op"] as? String, asciiIdentifier(op, allowsDot: true),
              exactInteger(payload["ts"]) != nil,
              let projectedNext = payload["n"] as? String,
              projectedNext.utf8.elementsEqual(claimedNextLetter.utf8),
              let word = payload["word"] as? String, isCanonicalWord(word),
              claimedNextLetter.utf8.count == 1,
              claimedNextLetter.utf8.allSatisfy({ (97...122).contains(Int($0)) })
        else { return nil }
        guard let result = engine.validatePinnedWordV2(
            word: word, requiredLetter: requiredLetter, usedLemmaIds: usedLemmaIds,
            minLength: minLength, topicFilter: topicFilter, revokedFormIds: revokedFormIds),
              case .accepted(let norm, _, let lemma, let next, _, _, _, _) = result,
              norm.utf8.elementsEqual(word.utf8), lemma > 0,
              next.utf8.elementsEqual(claimedNextLetter.utf8) else { return nil }
        return result
    }
}

enum PeerVerifyResult: Sendable {
    case valid
    case invalid(reason: String)
}

/// Deterministic cross-platform letter-transition rules matching `spec/duel_letter_vectors.json` (`duel-letters-2.0`).
enum LetterTransitionEngine {
    static let ruleVersion = "duel-letters-2.0"

    private static let enAlpha = Set("abcdefghijklmnopqrstuvwxyz")
    private static let ruAlpha = Set("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
    private static let tgAlpha = Set("абвгғдеёжзиӣйкқлмнопрстуӯфхҳчҷшъэюя")
    private static let uzAlpha = Set("abcdefghijklmnopqrstuvxyz'")
    private static let uzDigraphs: Set<String> = ["o'", "g'", "sh", "ch", "ng"]
    private static let ruStepBack: Set<Character> = ["ь", "ъ", "ы"]
    private static let ruTerminalMap: [Character: Character] = ["й": "и"]
    private static let tgTerminalMap: [Character: Character] = ["ӣ": "и"]
    private static let uzTerminalMap: [String: String] = ["ng": "n"]

    static func analyze(lang: String, raw: String) -> LetterAnalysis {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().precomposedStringWithCanonicalMapping
        if s.isEmpty || s.contains(where: { $0.isWhitespace }) {
            return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
        }

        switch lang {
        case "en":
            let stripped = String(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory != .nonspacingMark &&
                $0.properties.generalCategory != .spacingMark &&
                $0.properties.generalCategory != .enclosingMark
            }).lowercased()
            if stripped.contains(where: { !enAlpha.contains($0) }) {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            if stripped.count < 2 {
                return LetterAnalysis(valid: false, reason: .tooShort, norm: "", start: "", next: "")
            }
            return LetterAnalysis(
                valid: true,
                reason: nil,
                norm: stripped,
                start: String(stripped.first!),
                next: String(stripped.last!)
            )

        case "ru":
            if s.contains(where: { !ruAlpha.contains($0) }) {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            let norm = s.replacingOccurrences(of: "ё", with: "е")
            if norm.count < 2 {
                return LetterAnalysis(valid: false, reason: .tooShort, norm: "", start: "", next: "")
            }
            var nxt: Character?
            for ch in norm.reversed() {
                if !ruStepBack.contains(ch) {
                    nxt = ruTerminalMap[ch] ?? ch
                    break
                }
            }
            guard let nxt else {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            return LetterAnalysis(valid: true, reason: nil, norm: norm, start: String(norm.first!), next: String(nxt))

        case "tg":
            if s.contains(where: { !tgAlpha.contains($0) }) {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            if s.count < 2 {
                return LetterAnalysis(valid: false, reason: .tooShort, norm: "", start: "", next: "")
            }
            var nxt: Character?
            for ch in s.reversed() {
                if ch != "ъ" {
                    nxt = tgTerminalMap[ch] ?? ch
                    break
                }
            }
            guard let nxt else {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            return LetterAnalysis(valid: true, reason: nil, norm: s, start: String(s.first!), next: String(nxt))

        case "uz":
            let norm = s
                .replacingOccurrences(of: "\u{02BB}", with: "'")
                .replacingOccurrences(of: "\u{02BC}", with: "'")
                .replacingOccurrences(of: "\u{2019}", with: "'")
                .replacingOccurrences(of: "\u{2018}", with: "'")
                .replacingOccurrences(of: "`", with: "'")
            if norm.contains(where: { !uzAlpha.contains($0) }) {
                return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
            }
            let chars = Array(norm)
            var tokens: [String] = []
            var i = 0
            while i < chars.count {
                if i + 1 < chars.count {
                    let pair = String([chars[i], chars[i + 1]])
                    if uzDigraphs.contains(pair) {
                        tokens.append(pair)
                        i += 2
                        continue
                    }
                }
                let ch = chars[i]
                if ch == "c" {
                    return LetterAnalysis(valid: false, reason: .invalidScript, norm: "", start: "", next: "")
                }
                if ch != "'" {
                    tokens.append(String(ch))
                }
                i += 1
            }
            if tokens.count < 2 {
                return LetterAnalysis(valid: false, reason: .tooShort, norm: "", start: "", next: "")
            }
            let last = tokens.last!
            let nxt = uzTerminalMap[last] ?? last
            return LetterAnalysis(valid: true, reason: nil, norm: norm, start: tokens.first!, next: nxt)

        default:
            return LetterAnalysis(valid: false, reason: .unsupportedLang, norm: "", start: "", next: "")
        }
    }
}

/// New timed Duels use 30 seconds each; persisted 45-second rooms
/// retain their original bank size and older per-turn policies stay separate.
enum DuelChessClockPolicy: String {
    case thirty = "chess_30s"
    case fortyFive = "chess_45s"

    static let current = Self.thirty
    var bankMs: Int { self == .thirty ? 30_000 : 45_000 }
    var seconds: Int { bankMs / 1000 }
}

/// On-device duel word validator and lexicon index loaded from bundled `duel_lexicon_v2.json`.
final class DuelWordEngine: @unchecked Sendable {
    let lexiconVersion: String
    let ruleVersion: String
    let wordV2PackageUnambiguous: Bool
    private let wordsByLang: [String: [String: DuelLexiconEntry]]
    private let byStartLetter: [String: [String: [DuelLexiconEntry]]]
    private let inflectionsByLang: [String: [String: DuelInflectionTarget]]
    private let inflectionsByFormId: [String: [String: DuelInflectionTarget]]
    private let entriesById: [String: [Int64: DuelLexiconEntry]]

    static let shared: DuelWordEngine? = {
        guard let url = Bundle.main.url(forResource: "duel_lexicon_v2", withExtension: "json") else {
            return nil
        }
        return try? DuelWordEngine(url: url)
    }()

    convenience init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    init(data: Data) throws {
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let root = raw as? [String: Any] else {
            throw NSError(domain: "DuelWordEngine", code: 1)
        }
        self.lexiconVersion = root["lexicon_version"] as? String ?? ""
        self.ruleVersion = root["rule_version"] as? String ?? ""

        var wordV2PackageUnambiguous = true
        var wByLang: [String: [String: DuelLexiconEntry]] = [:]
        var sByLang: [String: [String: [DuelLexiconEntry]]] = [:]
        var idByLang: [String: [Int64: DuelLexiconEntry]] = [:]

        let wordsObj = root["words"] as? [String: Any] ?? [:]
        for (lang, listAny) in wordsObj {
            guard let rows = listAny as? [[Any]] else { continue }
            var wordMap: [String: DuelLexiconEntry] = [:]
            wordMap.reserveCapacity(rows.count)
            var startMap: [String: [DuelLexiconEntry]] = [:]
            var idMap: [Int64: DuelLexiconEntry] = [:]
            idMap.reserveCapacity(rows.count)

            for row in rows {
                guard row.count >= 6,
                      let idNum = row[0] as? NSNumber,
                      let norm = row[1] as? String,
                      let start = row[2] as? String,
                      let next = row[3] as? String,
                      let freqNum = row[4] as? NSNumber,
                      let pos = row[5] as? String else { continue }
                let id = idNum.int64Value
                let topic = row.count > 6 ? (row[6] as? String ?? "") : ""
                let exam = row.count > 7 ? (row[7] as? String ?? "") : ""
                let disp = row.count > 8 ? (row[8] as? String ?? "") : ""
                let entry = DuelLexiconEntry(
                    id: id,
                    norm: norm,
                    start: start,
                    next: next,
                    frequency: freqNum.intValue,
                    pos: pos,
                    topic: topic,
                    examTag: exam,
                    display: disp.isEmpty ? norm : disp
                )
                if lang == "en", wordMap[norm] != nil { wordV2PackageUnambiguous = false }
                wordMap[norm] = entry
                idMap[id] = entry
                startMap[start, default: []].append(entry)
            }
            wByLang[lang] = wordMap
            sByLang[lang] = startMap
            idByLang[lang] = idMap
        }

        var infMapAll: [String: [String: DuelInflectionTarget]] = [:]
        var infByIdAll: [String: [String: DuelInflectionTarget]] = [:]
        let infObj = root["inflections"] as? [String: Any] ?? [:]
        for (lang, listAny) in infObj {
            guard let rows = listAny as? [[Any]] else { continue }
            var map: [String: DuelInflectionTarget] = [:]
            var byFormId: [String: DuelInflectionTarget] = [:]
            map.reserveCapacity(rows.count)
            byFormId.reserveCapacity(rows.count)
            for (idx, row) in rows.enumerated() {
                guard row.count >= 3,
                      let form = row[0] as? String,
                      let idNum = row[1] as? NSNumber,
                      let nxt = row[2] as? String else { continue }
                let lemmaId = idNum.int64Value
                let fid = "\(lang):i:\(lemmaId):\(idx)"
                let target = DuelInflectionTarget(form: form, lemmaEntryId: lemmaId, next: nxt, formId: fid)
                if lang == "en", map[form] != nil || wByLang[lang]?[form] != nil {
                    wordV2PackageUnambiguous = false
                }
                map[form] = target
                byFormId[fid] = target
            }
            infMapAll[lang] = map
            infByIdAll[lang] = byFormId
        }

        self.wordV2PackageUnambiguous = wordV2PackageUnambiguous
        self.wordsByLang = wByLang
        self.byStartLetter = sByLang
        self.inflectionsByLang = infMapAll
        self.inflectionsByFormId = infByIdAll
        self.entriesById = idByLang
    }

    func supportsLanguage(_ lang: String) -> Bool {
        wordsByLang[lang] != nil
    }

    func allEntries(lang: String) -> [DuelLexiconEntry] {
        Array(wordsByLang[lang]?.values ?? [:].values)
    }

    func entry(lang: String, id: Int64) -> DuelLexiconEntry? {
        entriesById[lang]?[id]
    }

    /// Deterministic opaque form ID matching backend `lexiconIndex.ts` (`§30.18.2` zero raw word wire).
    func opaqueFormId(lang: String, normWord: String, lemmaEntryId: Int64, isInflectedForm: Bool) -> String {
        if isInflectedForm, let inf = inflectionsByLang[lang]?[normWord.lowercased()] {
            return inf.formId
        }
        return "\(lang):w:\(lemmaEntryId)"
    }

    /// Resolves an opaque ID-only wire payload (`<lang>:w:<id>` or `<lang>:i:<id>:<idx>`) locally (`§30.18.2`).
    func resolveApprovedForm(lang: String, formIdOrText: String, lemmaEntryId: Int64?) -> (normWord: String, displayWord: String)? {
        let trimmed = formIdOrText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":").map(String.init)
            let effectiveLang = (parts.first.flatMap { supportsLanguage($0) ? $0 : nil }) ?? lang
            if parts.count >= 4, parts[1] == "i", let target = inflectionsByFormId[effectiveLang]?[trimmed] {
                if let claimed = lemmaEntryId, claimed != target.lemmaEntryId {
                    return nil
                }
                return (target.form, target.form)
            }
            if parts.count >= 3, parts[1] == "w" {
                let parsedId = Int64(parts[2]) ?? lemmaEntryId
                if let lid = parsedId, let entry = entriesById[effectiveLang]?[lid] {
                    if let claimed = lemmaEntryId, claimed != entry.id {
                        return nil
                    }
                    return (entry.norm, entry.display)
                }
            }
            return nil
        }
        if trimmed.isEmpty {
            if let lid = lemmaEntryId, let entry = entriesById[lang]?[lid] {
                return (entry.norm, entry.display)
            }
            return nil
        }
        return (trimmed.lowercased(), trimmed)
    }

    func candidatesForLetter(
        lang: String,
        startLetter: String,
        usedLemmaIds: Set<Int64>,
        minLength: Int = 2,
        topicFilter: String = ""
    ) -> [DuelLexiconEntry] {
        guard let pool = byStartLetter[lang]?[startLetter.lowercased()] else { return [] }
        return pool.filter { entry in
            !usedLemmaIds.contains(entry.id) &&
            entry.norm.count >= minLength &&
            matchesTopicFilter(entry, filter: topicFilter)
        }
    }

    func remainingCountByLetter(
        lang: String,
        usedLemmaIds: Set<Int64>,
        minLength: Int = 2,
        topicFilter: String = ""
    ) -> [String: Int] {
        guard let map = byStartLetter[lang] else { return [:] }
        var out: [String: Int] = [:]
        for (letter, list) in map {
            out[letter] = list.count(where: {
                !usedLemmaIds.contains($0.id) &&
                $0.norm.count >= minLength &&
                matchesTopicFilter($0, filter: topicFilter)
            })
        }
        return out
    }

    func pickFallbackNextLetter(
        lang: String,
        preferred: String,
        usedLemmaIds: Set<Int64>,
        minLength: Int = 2,
        topicFilter: String = ""
    ) -> (String, Bool) {
        if !candidatesForLetter(lang: lang, startLetter: preferred, usedLemmaIds: usedLemmaIds, minLength: minLength, topicFilter: topicFilter).isEmpty {
            return (preferred, false)
        }
        let counts = remainingCountByLetter(lang: lang, usedLemmaIds: usedLemmaIds, minLength: minLength, topicFilter: topicFilter)
        let best = counts.filter { $0.value > 0 }.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return $0.key < $1.key
        }.first?.key
        if let best {
            return (best, best != preferred)
        }
        return (preferred, false)
    }

    func validateLocalMove(
        lang: String,
        rawInput: String,
        requiredLetter: String,
        usedLemmaIds: Set<Int64>,
        minLength: Int = 2,
        topicFilter: String = "",
        nextMinLength: Int? = nil
    ) -> DuelValidationResult {
        guard supportsLanguage(lang) else {
            return .rejected(reason: .unsupportedLang, expectedLetter: requiredLetter, minLength: minLength)
        }
        // Validate committed English input before the legacy transition analyzer normalizes it.
        // Allow at most a single trailing ASCII space (common with mobile keyboards).
        let candidateInput = lang == "en" ? Self.stripSingleTrailingAsciiSpace(rawInput) : rawInput
        if lang == "en" && (candidateInput.isEmpty || !candidateInput.utf8.allSatisfy({ byte in
            (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
        })) {
            return .rejected(reason: .invalidScript, expectedLetter: requiredLetter, minLength: minLength)
        }
        let analysis = LetterTransitionEngine.analyze(lang: lang, raw: candidateInput)
        guard analysis.valid else {
            return .rejected(reason: analysis.reason ?? .invalidScript, expectedLetter: requiredLetter, minLength: minLength)
        }
        if analysis.norm.count < minLength {
            return .rejected(reason: .belowMinLength, expectedLetter: requiredLetter, minLength: minLength)
        }
        if !requiredLetter.isEmpty && analysis.start != requiredLetter.lowercased() {
            return .rejected(reason: .wrongStartLetter, expectedLetter: requiredLetter, minLength: minLength)
        }

        if let direct = wordsByLang[lang]?[analysis.norm] {
            if usedLemmaIds.contains(direct.id) {
                return .rejected(reason: .alreadyUsedLemma, expectedLetter: requiredLetter, minLength: minLength)
            }
            if !matchesTopicFilter(direct, filter: topicFilter) {
                return .rejected(reason: .outOfTopic, expectedLetter: requiredLetter, minLength: minLength)
            }
            var nextUsed = usedLemmaIds
            nextUsed.insert(direct.id)
            let (nextLetter, fallback) = pickFallbackNextLetter(
                lang: lang,
                preferred: direct.next,
                usedLemmaIds: nextUsed,
                minLength: nextMinLength ?? minLength,
                topicFilter: topicFilter
            )
            return .accepted(
                normWord: direct.norm,
                displayWord: direct.display,
                lemmaEntryId: direct.id,
                nextLetter: nextLetter,
                isInflectedForm: false,
                pos: direct.pos,
                frequency: direct.frequency,
                usedFallbackLetter: fallback
            )
        }

        if let inflected = inflectionsByLang[lang]?[analysis.norm] {
            if usedLemmaIds.contains(inflected.lemmaEntryId) {
                return .rejected(reason: .alreadyUsedLemma, expectedLetter: requiredLetter, minLength: minLength)
            }
            let parent = entriesById[lang]?[inflected.lemmaEntryId]
            if let parent, !matchesTopicFilter(parent, filter: topicFilter) {
                return .rejected(reason: .outOfTopic, expectedLetter: requiredLetter, minLength: minLength)
            }
            var nextUsed = usedLemmaIds
            nextUsed.insert(inflected.lemmaEntryId)
            let (nextLetter, fallback) = pickFallbackNextLetter(
                lang: lang,
                preferred: inflected.next,
                usedLemmaIds: nextUsed,
                minLength: nextMinLength ?? minLength,
                topicFilter: topicFilter
            )
            return .accepted(
                normWord: inflected.form,
                displayWord: inflected.form,
                lemmaEntryId: inflected.lemmaEntryId,
                nextLetter: nextLetter,
                isInflectedForm: true,
                pos: parent?.pos ?? "",
                frequency: parent?.frequency ?? 0,
                usedFallbackLetter: fallback
            )
        }

        return .rejected(reason: .notInLexicon, expectedLetter: requiredLetter, minLength: minLength)
    }

    func verifyPeerMove(
        lang: String,
        submittedText: String,
        expectedStartLetter: String,
        claimedLemmaEntryId: Int64?,
        claimedNextLetter: String,
        usedLemmaIds: Set<Int64>,
        minLength: Int = 2,
        topicFilter: String = ""
    ) -> PeerVerifyResult {
        guard supportsLanguage(lang) else { return .invalid(reason: "UNSUPPORTED_LANG") }
        let check = validateLocalMove(
            lang: lang,
            rawInput: submittedText,
            requiredLetter: expectedStartLetter,
            usedLemmaIds: usedLemmaIds,
            minLength: minLength,
            topicFilter: topicFilter
        )
        switch check {
        case .rejected(let reason, _, _):
            return .invalid(reason: reason.rawValue)
        case .accepted(_, _, let lemmaEntryId, let nextLetter, _, _, _, _):
            if let claimed = claimedLemmaEntryId, claimed != lemmaEntryId {
                return .invalid(reason: "LEMMA_ID_MISMATCH")
            }
            if !claimedNextLetter.isEmpty && claimedNextLetter.lowercased() != nextLetter.lowercased() {
                return .invalid(reason: "NEXT_LETTER_MISMATCH")
            }
            return .valid
        }
    }

    /// Exact online word metadata. Unlike the offline bot, a trusted room
    /// cannot substitute a fallback next letter. The revocation set must be
    /// a fresh, externally verified snapshot; absence never means empty.
    func validatePinnedWordV2(word: String, requiredLetter: String,
                              usedLemmaIds: Set<Int64>, minLength: Int,
                              topicFilter: String, revokedFormIds: Set<String>?) -> DuelValidationResult? {
        guard let revokedFormIds, wordV2PackageUnambiguous, DuelWordV2Wire.isCanonicalWord(word),
              (2...5).contains(minLength), word.utf8.count >= minLength,
              requiredLetter.utf8.count == 1,
              requiredLetter.utf8.allSatisfy({ (97...122).contains(Int($0)) }),
              word.utf8.first == requiredLetter.utf8.first else { return nil }

        func validNext(_ next: String) -> Bool {
            next.utf8.count == 1 && next.utf8.allSatisfy { (97...122).contains(Int($0)) }
        }

        if let entry = wordsByLang["en"]?[word] {
            guard entry.id > 0, entry.norm.utf8.elementsEqual(word.utf8),
                  entry.start.utf8.elementsEqual(requiredLetter.utf8), validNext(entry.next),
                  !usedLemmaIds.contains(entry.id), matchesTopicFilter(entry, filter: topicFilter),
                  !revokedFormIds.contains("en:w:\(entry.id)") else { return nil }
            return .accepted(normWord: entry.norm, displayWord: entry.display,
                lemmaEntryId: entry.id, nextLetter: entry.next, isInflectedForm: false,
                pos: entry.pos, frequency: entry.frequency, usedFallbackLetter: false)
        }
        guard let form = inflectionsByLang["en"]?[word], form.lemmaEntryId > 0,
              form.form.utf8.elementsEqual(word.utf8), validNext(form.next),
              let parent = entriesById["en"]?[form.lemmaEntryId], parent.id == form.lemmaEntryId,
              !usedLemmaIds.contains(parent.id), matchesTopicFilter(parent, filter: topicFilter),
              !revokedFormIds.contains(form.formId)
        else { return nil }
        return .accepted(normWord: form.form, displayWord: form.form,
            lemmaEntryId: parent.id, nextLetter: form.next, isInflectedForm: true,
            pos: parent.pos, frequency: parent.frequency, usedFallbackLetter: false)
    }

    private func matchesTopicFilter(_ entry: DuelLexiconEntry, filter: String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if f.isEmpty || f == "all" { return true }
        switch f {
        case "ielts": return entry.examTag.lowercased() == "ielts"
        case "toefl": return entry.examTag.lowercased() == "toefl"
        case "torfl", "torfl_patent": return entry.examTag.lowercased().hasPrefix("torfl")
        default: return entry.topic.lowercased() == f
        }
    }

    /// Removes at most one trailing ASCII space so mobile keyboard auto-space after a word is accepted.
    static func stripSingleTrailingAsciiSpace(_ raw: String) -> String {
        if raw.hasSuffix(" ") && !raw.hasSuffix("  ") {
            return String(raw.dropLast())
        }
        return raw
    }

    /// Match header sequence counts completed moves, not the move now being submitted.
    /// The move that reaches 12 or 24 still uses the preceding header's minimum.
    static func minimumWordLengthAfterAcceptedEvents(matchFormat: String, completedEvents: Int,
                                                     currentMinLength: Int = 2) -> Int {
        guard matchFormat == "escalating" else { return currentMinLength }
        return completedEvents >= 24 ? 5 : (completedEvents >= 12 ? 4 : 2)
    }

    static func minimumWordLengthForObservedEvent(matchFormat: String, eventSeq: Int) -> Int? {
        guard eventSeq > 0 else { return nil }
        return minimumWordLengthAfterAcceptedEvents(matchFormat: matchFormat, completedEvents: eventSeq - 1)
    }

    /// Resolves turn length in seconds for the given timer policy and format (default: 45s).
    static func turnDurationSeconds(forTimerPolicy policy: String, matchFormat: String = "classic", turnSeq: Int = 0) -> TimeInterval {
        if policy == "untimed" || DuelChessClockPolicy(rawValue: policy) != nil { return 0 }
        if matchFormat == "escalating" && turnSeq >= 24 { return 15 }
        if matchFormat == "escalating" && turnSeq >= 12 { return 20 }
        if matchFormat == "three_lives" { return 35 }
        switch policy {
        case "per_turn_60s": return 60
        case "per_turn_45s": return 45
        case "per_turn_30s": return 30
        case "per_turn_20s": return 20
        case "per_turn_15s": return 15
        default: return 45
        }
    }
}
