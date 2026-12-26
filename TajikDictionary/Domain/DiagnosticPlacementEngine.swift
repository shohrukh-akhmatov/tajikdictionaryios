import Foundation
import CryptoKit

enum DiagnosticMode: String, Codable {
    case quick = "QUICK"
    case full = "FULL"
}

/// Self-estimate changes the first probe only; never contributes to scored evidence.
enum DiagnosticAnchor: String, Codable, CaseIterable, Hashable {
    case starter, basics, intermediate, advanced
    var startBand: Int {
        switch self { case .starter: return 0; case .basics: return 1; case .intermediate: return 3; case .advanced: return 4 }
    }
    var title: String {
        switch self {
        case .starter: return AppLanguage.localized("Just starting")
        case .basics: return AppLanguage.localized("Basics (A1–A2)")
        case .intermediate: return AppLanguage.localized("Intermediate (B1–B2)")
        case .advanced: return AppLanguage.localized("Advanced / IELTS 7+ (B2–C1)")
        }
    }
}

extension DictionaryMode {
    var supportsEnglishPractice: Bool { partner == .english }
}

private func safePracticeCue(_ cue: String, answers: [String]) -> String {
    func tokens(_ value: String) -> String {
        DiagnosticAnswerGrader.normalize(value)
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
    let words = " " + tokens(cue) + " "
    guard !answers.contains(where: {
        let answer = tokens($0)
        return !answer.isEmpty && words.contains(" " + answer + " ")
    }) else { return "" }
    return cue
}

struct DiagnosticGrammarField: Identifiable, Hashable {
    let id: String
    let name: String
    let units: [String]

    var maxBand: Int {
        units.map { DiagnosticBand.band(for: String($0.split(separator: "-").first ?? "A0")) }.max() ?? 0
    }
}

struct DiagnosticBlankSpec: Hashable {
    let role: String
    let fieldId: String?
    let targets: String?
    let cefr: String?
    let examTags: [String]
    let cueEn: String
    let cueTg: String
    let cueRu: String
    let cueUz: String
    let firstLetterHint: String
    let accepted: [String]
    let typoTolerance: Bool

    func localizedCue(languageCode: String) -> String {
        let cue: String
        switch languageCode.lowercased() {
        case "tg": cue = cueTg
        case "ru": cue = cueRu
        case "uz": cue = cueUz
        default: return ""
        }
        return safePracticeCue(cue, answers: accepted)
    }
}

enum DiagnosticItemKind {
    case dualCloze(DiagnosticDualClozeItem)
    case morphology(DiagnosticMorphologyItem)
    case vocabProbe(DiagnosticVocabProbe)
    case listening(DiagnosticListeningItem)

    var id: String {
        switch self {
        case .dualCloze(let x): return x.id
        case .morphology(let x): return x.id
        case .vocabProbe(let x): return x.id
        case .listening(let x): return x.id
        }
    }

    var level: String {
        switch self {
        case .dualCloze(let x): return x.level
        case .morphology(let x): return x.level
        case .vocabProbe(let x): return x.level
        case .listening(let x): return x.level
        }
    }

    var band: Int { DiagnosticBand.band(for: level) }
}

struct DiagnosticDualClozeItem: Identifiable, Hashable {
    let id: String
    let level: String
    let prompt: String
    let blanks: [DiagnosticBlankSpec]
}

struct DiagnosticMorphologyItem: Identifiable, Hashable {
    let id: String
    let level: String
    let fieldId: String
    let targets: String
    let prompt: String
    let cueEn: String
    let accepted: [String]
}

struct DiagnosticVocabProbe: Identifiable, Hashable {
    let id: String
    let level: String
    let freqBand: String
    let examTags: [String]
    let prompt: String
    let cueTg: String
    let cueRu: String
    let cueUz: String
    let firstLetterHint: String
    let accepted: [String]
    let typoTolerance: Bool
    let collocationLocked: Bool

    func localizedCue(languageCode: String) -> String {
        let cue: String
        switch languageCode.lowercased() {
        case "tg": cue = cueTg
        case "ru": cue = cueRu
        case "uz": cue = cueUz
        default: return ""
        }
        return safePracticeCue(cue, answers: accepted)
    }
}

struct DiagnosticListeningItem: Identifiable, Hashable {
    let id: String
    let level: String
    let audioFile: String
    let promptWithBlank: String
    let cueTg: String
    let cueRu: String
    let cueUz: String
    let firstLetterHint: String
    let accepted: [String]

    func localizedCue(languageCode: String) -> String {
        let cue: String
        switch languageCode.lowercased() {
        case "tg": cue = cueTg
        case "ru": cue = cueRu
        case "uz": cue = cueUz
        default: return ""
        }
        return safePracticeCue(cue, answers: accepted)
    }
}

struct DiagnosticPayload {
    let fingerprint: String
    let schemaVersion: Int
    let grammarFields: [DiagnosticGrammarField]
    let dualClozeItems: [DiagnosticDualClozeItem]
    let morphologyItems: [DiagnosticMorphologyItem]
    let examVocabProbes: [DiagnosticVocabProbe]
    let listeningItems: [DiagnosticListeningItem]

    let dualById: [String: DiagnosticDualClozeItem]
    let morphById: [String: DiagnosticMorphologyItem]
    let vocabById: [String: DiagnosticVocabProbe]
    let listeningById: [String: DiagnosticListeningItem]
}

/// Local provenance from an admitted, completed audio play; not a server or
/// cryptographic attestation. A missing/unknown stamp must never measure legacy answers.
struct DiagnosticListeningEvidence: Hashable, Codable {
    static let currentVersion = 1
    let version: Int
    let payloadFingerprint: String
    let itemID: String
    let audioFile: String

    static func completed(payload: DiagnosticPayload, item: DiagnosticListeningItem) -> Self {
        .init(version: currentVersion, payloadFingerprint: payload.fingerprint,
              itemID: item.id, audioFile: item.audioFile)
    }

    func matches(payload: DiagnosticPayload, item: DiagnosticListeningItem) -> Bool {
        version == Self.currentVersion &&
            payloadFingerprint.utf8.elementsEqual(payload.fingerprint.utf8) &&
            itemID.utf8.elementsEqual(item.id.utf8) &&
            audioFile.utf8.elementsEqual(item.audioFile.utf8)
    }
}

struct DiagnosticRecordedResponse: Hashable, Codable {
    let itemId: String
    var singleInput: String = ""
    var blankInputs: [String] = []
    // Optional fields decode old saved drafts without changing their responses.
    var listeningEvidence: DiagnosticListeningEvidence? = nil
}

struct PracticeEvidence: Codable, Equatable {
    private(set) var correct = 0
    private(set) var answered = 0
    private(set) var offered = 0
    var measured: Bool { answered >= 3 }

    mutating func add(_ answer: String, accepted: [String]) {
        offered += 1
        guard !DiagnosticAnswerGrader.normalize(answer).isEmpty else { return }
        answered += 1
        if DiagnosticAnswerGrader.gradeBlank(answer, accepted: accepted, typoTolerance: false) {
            correct += 1
        }
    }

    var localizedGuidance: String {
        guard measured else { return AppLanguage.localized("Not measured (\(answered) answered)") }
        return AppLanguage.localized("\(correct)/\(answered) correct") + " · " + (correct == answered ? AppLanguage.localized("Try harder practice") : AppLanguage.localized("Review missed items"))
    }

    var guidance: String {
        guard measured else { return "Not measured (\(answered) answered)" }
        return "\(correct)/\(answered) correct · " + (correct == answered ? "Try harder practice" : "Review missed items")
    }
}

struct DiagnosticReport: Codable, Equatable {
    var grammar = PracticeEvidence()
    var vocabulary = PracticeEvidence()
    var listening = PracticeEvidence()
    var listeningSkipped = false
    // Older aggregate reports retain their original counts, but do not imply
    // that their audio was played. Keep provenance optional for JSON compatibility.
    var listeningEvidenceVersion: Int? = nil
    var unverifiedListeningOffers: Int? = nil

    var hasUnverifiedListeningEvidence: Bool {
        listening.offered > 0 &&
            (listeningEvidenceVersion != DiagnosticListeningEvidence.currentVersion || unverifiedListeningOffers != 0)
    }

    var localizedListeningGuidance: String {
        if listeningSkipped { return AppLanguage.localized("Not measured · skipped (\(listening.answered) answered)") }
        if listening.offered == 0 { return AppLanguage.localized("Not measured · not offered") }
        if hasUnverifiedListeningEvidence {
            return AppLanguage.localized("Not measured · previous audio evidence unavailable")
        }
        return listening.localizedGuidance
    }

    var listeningGuidance: String {
        if listeningSkipped { return "Not measured · skipped (\(listening.answered) answered)" }
        if listening.offered == 0 { return "Not measured · not offered" }
        if hasUnverifiedListeningEvidence { return "Not measured · previous audio evidence unavailable" }
        return listening.guidance
    }
}

struct PracticeDraft: Codable {
    let fingerprint: String
    let mode: DiagnosticMode
    var responses: [DiagnosticRecordedResponse]
    // Missing in legacy drafts: retain their original unanchored probe order.
    var anchor: DiagnosticAnchor? = nil
    // Missing means the historical adaptive order, including anchor-only
    // first-probe drafts. New directional routing is explicitly versioned.
    var routingVersion: Int? = nil
    // Only a validated v3 Quick prefix can be credited in a v3/v4 Full draft.
    var quickPrefixCount: Int? = nil
}

struct PracticeState: Codable {
    var draft: PracticeDraft?
    var report: DiagnosticReport?
}

enum DiagnosticBand {
    static func band(for code: String) -> Int {
        switch code.uppercased() {
        case "A0": return 0
        case "A1": return 1
        case "A2": return 2
        case "B1": return 3
        case "B2": return 4
        case "C1": return 5
        case "C2": return 6
        default: return 0
        }
    }

    static func cefr(for band: Int) -> CefrLevel {
        switch max(0, min(6, band)) {
        case 0: return .a0
        case 1: return .a1
        case 2: return .a2
        case 3: return .b1
        case 4: return .b2
        case 5: return .c1
        default: return .c2
        }
    }
}

/// Bound a single submitted item's raw answer before any normalization,
/// adaptive replay, scoring, or preference write. Separators count between
/// distinct logical fields; the original strings stay unchanged.
enum DiagnosticPlacementInputBudget {
    static let maxBytes = 4_000

    static func admits(singleInput: String = "", blankInputs: [String] = []) -> Bool {
        var remaining = maxBytes
        func consume(_ value: String) -> Bool {
            // Only inspect at most the remaining budget plus one byte.
            let count = value.utf8.prefix(remaining + 1).count
            guard count <= remaining else { return false }
            remaining -= count
            return true
        }
        guard consume(singleInput) else { return false }
        for (index, blank) in blankInputs.enumerated() {
            if index > 0 || !singleInput.isEmpty {
                guard remaining > 0 else { return false }
                remaining -= 1
            }
            guard consume(blank) else { return false }
        }
        return true
    }

    static func admits(_ response: DiagnosticRecordedResponse) -> Bool {
        admits(singleInput: response.singleInput, blankInputs: response.blankInputs)
    }

    static func admits(_ draft: PracticeDraft) -> Bool {
        // Progressive listening is a new Full-only routing version. Quick
        // drafts keep their exact original nine-item v3 sequence.
        guard draft.routingVersion != 4 || draft.mode == .full else { return false }
        let sectioned = draft.routingVersion == 3 || draft.routingVersion == 4
        let maxResponses = draft.mode == .quick ? 9 : (sectioned ? 28 : 23)
        return draft.responses.count <= maxResponses && draft.responses.allSatisfy { admits($0) }
    }
}

enum DiagnosticAnswerGrader {
    private static let ukUsPairs: [String: String] = [
        "practise": "practice", "practice": "practise",
        "colour": "color", "color": "colour",
        "favour": "favor", "favor": "favour",
        "organise": "organize", "organize": "organise",
        "realise": "realize", "realize": "realise",
        "recognise": "recognize", "recognize": "recognise",
        "recognising": "recognizing", "recognizing": "recognising",
        "authorise": "authorize", "authorize": "authorise",
        "urbanisation": "urbanization", "urbanization": "urbanisation",
        "centre": "center", "center": "centre",
        "travelling": "traveling", "traveling": "travelling",
        "cancelled": "canceled", "canceled": "cancelled",
        "programme": "program", "program": "programme",
        "notarised": "notarized", "notarized": "notarised",
        "minimise": "minimize", "minimize": "minimise",
    ]

    static func normalize(_ raw: String) -> String {
        var mapped = String()
        mapped.reserveCapacity(raw.count)
        for ch in raw.trimmingCharacters(in: .whitespacesAndNewlines) {
            switch ch {
            case "\u{2019}", "\u{2018}", "\u{02BB}", "\u{02BC}", "`":
                mapped.append("'")
            default:
                mapped.append(ch)
            }
        }
        var scalars = Array(mapped.unicodeScalars)
        while let last = scalars.last,
              last == "." || last == "!" || last == "?" || CharacterSet.whitespacesAndNewlines.contains(last) {
            scalars.removeLast()
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    static func levenshteinAtMostOne(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ca = Array(a)
        let cb = Array(b)
        if abs(ca.count - cb.count) > 1 { return false }
        if ca.count == cb.count {
            var diffs = 0
            for i in ca.indices where ca[i] != cb[i] {
                diffs += 1
                if diffs > 1 { return false }
            }
            return true
        }
        let shorter = ca.count < cb.count ? ca : cb
        let longer = ca.count < cb.count ? cb : ca
        var i = 0
        var j = 0
        var edits = 0
        while i < shorter.count && j < longer.count {
            if shorter[i] == longer[j] {
                i += 1
                j += 1
            } else {
                edits += 1
                if edits > 1 { return false }
                j += 1
            }
        }
        return true
    }

    static func gradeBlank(_ rawInput: String, accepted: [String], typoTolerance: Bool) -> Bool {
        guard DiagnosticPlacementInputBudget.admits(singleInput: rawInput) else { return false }
        let norm = normalize(rawInput)
        if norm.isEmpty { return false }
        let normAccepted = accepted.map(normalize)
        if normAccepted.contains(norm) { return true }
        if let alt = ukUsPairs[norm], normAccepted.contains(alt) { return true }
        if typoTolerance && norm.count >= 5 && !norm.contains(" ") {
            return normAccepted.contains { acc in
                acc.count >= 5 && !acc.contains(" ") && levenshteinAtMostOne(norm, acc)
            }
        }
        return false
    }
}

enum DiagnosticLoader {
    static func loadBundled() throws -> DiagnosticPayload {
        guard let url = Bundle.main.url(forResource: "placement_diagnostic", withExtension: "json") else {
            throw NSError(domain: "DiagnosticLoader", code: 404, userInfo: [NSLocalizedDescriptionKey: "placement_diagnostic.json not found"])
        }
        return try load(from: url)
    }

    static func load(from url: URL) throws -> DiagnosticPayload {
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "DiagnosticLoader", code: 422, userInfo: [NSLocalizedDescriptionKey: "Invalid placement_diagnostic.json"])
        }
        let fields = (root["grammar_fields"] as? [[String: Any]] ?? []).map { o in
            DiagnosticGrammarField(
                id: o["id"] as? String ?? "",
                name: o["name"] as? String ?? "",
                units: o["units"] as? [String] ?? []
            )
        }
        let duals = (root["dual_cloze_items"] as? [[String: Any]] ?? []).map { o in
            let blanks = (o["blanks"] as? [[String: Any]] ?? []).map { b in
                DiagnosticBlankSpec(
                    role: b["role"] as? String ?? "",
                    fieldId: b["field_id"] as? String,
                    targets: b["targets"] as? String,
                    cefr: b["cefr"] as? String,
                    examTags: b["exam_tags"] as? [String] ?? [],
                    cueEn: b["cue_en"] as? String ?? "",
                    cueTg: b["cue_tg"] as? String ?? "",
                    cueRu: b["cue_ru"] as? String ?? "",
                    cueUz: b["cue_uz"] as? String ?? "",
                    firstLetterHint: b["first_letter_hint"] as? String ?? "",
                    accepted: b["accepted"] as? [String] ?? [],
                    typoTolerance: b["typo_tolerance"] as? Bool ?? false
                )
            }
            return DiagnosticDualClozeItem(
                id: o["id"] as? String ?? "",
                level: o["level"] as? String ?? "",
                prompt: o["prompt"] as? String ?? "",
                blanks: blanks
            )
        }
        let morphs = (root["morphology_items"] as? [[String: Any]] ?? []).map { o in
            DiagnosticMorphologyItem(
                id: o["id"] as? String ?? "",
                level: o["level"] as? String ?? "",
                fieldId: o["field_id"] as? String ?? "",
                targets: o["targets"] as? String ?? "",
                prompt: o["prompt"] as? String ?? "",
                cueEn: o["cue_en"] as? String ?? "",
                accepted: o["accepted"] as? [String] ?? []
            )
        }
        let vocabs = (root["exam_vocab_probes"] as? [[String: Any]] ?? []).map { o in
            DiagnosticVocabProbe(
                id: o["id"] as? String ?? "",
                level: o["level"] as? String ?? "",
                freqBand: o["freq_band"] as? String ?? "",
                examTags: o["exam_tags"] as? [String] ?? [],
                prompt: o["prompt"] as? String ?? "",
                cueTg: o["cue_tg"] as? String ?? "",
                cueRu: o["cue_ru"] as? String ?? "",
                cueUz: o["cue_uz"] as? String ?? "",
                firstLetterHint: o["first_letter_hint"] as? String ?? "",
                accepted: o["accepted"] as? [String] ?? [],
                typoTolerance: o["typo_tolerance"] as? Bool ?? true,
                collocationLocked: o["collocation_locked"] as? Bool ?? false
            )
        }
        let listens = (root["listening_items"] as? [[String: Any]] ?? []).map { o in
            DiagnosticListeningItem(
                id: o["id"] as? String ?? "",
                level: o["level"] as? String ?? "",
                audioFile: o["audio_file"] as? String ?? "",
                promptWithBlank: o["prompt_with_blank"] as? String ?? "",
                cueTg: o["cue_tg"] as? String ?? "",
                cueRu: o["cue_ru"] as? String ?? "",
                cueUz: o["cue_uz"] as? String ?? "",
                firstLetterHint: o["first_letter_hint"] as? String ?? "",
                accepted: o["accepted"] as? [String] ?? []
            )
        }
        let ids = duals.map(\.id) + morphs.map(\.id) + vocabs.map(\.id) + listens.map(\.id)
        let levels = duals.map(\.level) + morphs.map(\.level) + vocabs.map(\.level) + listens.map(\.level)
        func valid(_ values: [String]) -> Bool {
            !values.isEmpty && values.allSatisfy { !DiagnosticAnswerGrader.normalize($0).isEmpty }
        }
        guard (root["schema_version"] as? NSNumber)?.intValue == 1,
              valid(ids), Set(ids).count == ids.count,
              levels.allSatisfy({ ["A0","A1","A2","B1","B2","C1","C2"].contains($0) }),
              duals.count >= 8, morphs.count >= 4, vocabs.count >= 8, listens.count >= 3,
              duals.allSatisfy({ item in
                  item.prompt.contains("___") && item.blanks.map(\.role).sorted() == ["grammar","vocab"]
                    && item.blanks.allSatisfy { valid($0.accepted) }
              }),
              morphs.allSatisfy({ !$0.prompt.isEmpty && valid($0.accepted) }),
              vocabs.allSatisfy({ !$0.prompt.isEmpty && valid($0.accepted) }),
              Set(listens.map(\.audioFile)).count == listens.count,
              listens.allSatisfy({ !$0.audioFile.isEmpty && !$0.promptWithBlank.isEmpty && valid($0.accepted) })
        else { throw CocoaError(.fileReadCorruptFile) }
        return DiagnosticPayload(
            fingerprint: Data(SHA256.hash(data: data)).base64EncodedString(),
            schemaVersion: (root["schema_version"] as? NSNumber)?.intValue ?? 1,
            grammarFields: fields,
            dualClozeItems: duals,
            morphologyItems: morphs,
            examVocabProbes: vocabs,
            listeningItems: listens,
            dualById: Dictionary(uniqueKeysWithValues: duals.map { ($0.id, $0) }),
            morphById: Dictionary(uniqueKeysWithValues: morphs.map { ($0.id, $0) }),
            vocabById: Dictionary(uniqueKeysWithValues: vocabs.map { ($0.id, $0) }),
            listeningById: Dictionary(uniqueKeysWithValues: listens.map { ($0.id, $0) })
        )
    }
}

enum DiagnosticPlacementEngine {
    private static let irtGrid: [Double] = (0..<25).map { -3.0 + Double($0) * 0.25 }

    private final class GrammarIrtEstimator {
        private var posterior: [Double]
        private(set) var observations = 0

        init() {
            let raw = irtGrid.map { t in
                exp(-0.5 * pow((t + 1.2) / 1.8, 2))
            }
            let s = raw.reduce(0, +)
            self.posterior = s > 0 ? raw.map { $0 / s } : Array(repeating: 1.0 / Double(raw.count), count: raw.count)
        }

        func update(band: Int, correct: Bool) {
            observations += 1
            let b = Double(max(0, min(6, band)) - 3)
            let a = 1.45
            for i in irtGrid.indices {
                let pRaw = 1.0 / (1.0 + exp(-a * (irtGrid[i] - b)))
                let p = 0.04 + 0.92 * pRaw
                posterior[i] *= correct ? p : (1.0 - p)
            }
            let s = posterior.reduce(0, +)
            if s > 0 {
                for i in posterior.indices { posterior[i] /= s }
            } else {
                posterior = Array(repeating: 1.0 / Double(posterior.count), count: posterior.count)
            }
        }

        func eapTheta() -> Double {
            zip(irtGrid, posterior).reduce(0.0) { $0 + $1.0 * $1.1 }
        }

        func standardError() -> Double {
            let mean = eapTheta()
            let variance = zip(irtGrid, posterior).reduce(0.0) { $0 + pow($1.0 - mean, 2) * $1.1 }
            return sqrt(variance)
        }

        func estimatedBand() -> Int {
            max(0, min(6, Int((eapTheta() + 3.0).rounded())))
        }

        func fisherInformation(band: Int) -> Double {
            let theta = eapTheta()
            let b = Double(max(0, min(6, band)) - 3)
            let a = 1.45
            let p = 1.0 / (1.0 + exp(-a * (theta - b)))
            return a * a * p * (1.0 - p)
        }
    }

    private final class VocabBayesianEstimator {
        private var posterior: [Double] = [0.16, 0.22, 0.20, 0.16, 0.12, 0.08, 0.06]
        private(set) var observations = 0

        func update(band: Int, correct: Bool) {
            observations += 1
            let b = Double(max(0, min(6, band)))
            let slope = 1.35
            for k in 0...6 {
                let pRaw = 1.0 / (1.0 + exp(-slope * (Double(k) - b)))
                let p = 0.03 + 0.94 * pRaw
                posterior[k] *= correct ? p : (1.0 - p)
            }
            let s = posterior.reduce(0, +)
            if s > 0 {
                for k in posterior.indices { posterior[k] /= s }
            } else {
                posterior = Array(repeating: 1.0 / 7.0, count: 7)
            }
        }

        func expectedBand() -> Double {
            posterior.enumerated().reduce(0.0) { $0 + Double($1.offset) * $1.element }
        }

        func standardDeviation() -> Double {
            let mean = expectedBand()
            let variance = posterior.enumerated().reduce(0.0) { $0 + pow(Double($1.offset) - mean, 2) * $1.element }
            return sqrt(variance)
        }

        func estimatedBand() -> Int {
            max(0, min(6, Int(expectedBand().rounded())))
        }
    }

    static func evaluate(payload: DiagnosticPayload, mode: DiagnosticMode,
                         responses: [DiagnosticRecordedResponse], skipListening: Bool) -> DiagnosticReport {
        var result = DiagnosticReport()
        // Unknown oversized input is not evidence of either a correct or
        // incorrect answer. The mounted save path refuses this case entirely.
        guard responses.allSatisfy({ DiagnosticPlacementInputBudget.admits($0) }) else { return result }
        result.listeningSkipped = skipListening
        result.listeningEvidenceVersion = DiagnosticListeningEvidence.currentVersion
        var unverifiedListeningOffers = 0
        var seen = Set<String>()
        for response in responses where seen.insert(response.itemId).inserted {
            let id = response.itemId
            if let item = payload.dualById[id] {
                for (index, blank) in item.blanks.enumerated() {
                    let answer = response.blankInputs.indices.contains(index) ? response.blankInputs[index] : ""
                    if blank.role == "grammar" {
                        result.grammar.add(answer, accepted: blank.accepted)
                    } else {
                        result.vocabulary.add(answer, accepted: blank.accepted)
                    }
                }
            } else if let item = payload.morphById[id] {
                result.grammar.add(response.singleInput, accepted: item.accepted)
            } else if let item = payload.vocabById[id] {
                result.vocabulary.add(response.singleInput, accepted: item.accepted)
            } else if mode == .full, let item = payload.listeningById[id] {
                if response.listeningEvidence?.matches(payload: payload, item: item) == true {
                    result.listening.add(response.singleInput, accepted: item.accepted)
                } else {
                    // Preserve the historical offered item/sequence, but never
                    // count its unqualified input as an answered listening item.
                    result.listening.add("", accepted: item.accepted)
                    unverifiedListeningOffers += 1
                }
            }
        }
        result.unverifiedListeningOffers = unverifiedListeningOffers
        return result
    }

    /// Adaptive selection only; never add or infer scored evidence. Two
    /// consecutive real same-direction responses move one band; an unanswered
    /// offer breaks the streak without reducing the current ability target.
    private struct DirectionalBand {
        var target: Int
        private let minimumBand: Int
        private var previousCorrect: Bool?
        private var streak = 0
        init(_ anchor: Int, minimumBand: Int = 0) {
            self.minimumBand = minimumBand
            target = min(6, max(minimumBand, anchor))
        }

        mutating func observe(actualBand: Int, answered: Int, correct: Int, allowRebase: Bool = true) {
            guard answered > 0 else { previousCorrect = nil; streak = 0; return }
            let actual = min(6, max(minimumBand, actualBand))
            if target != actual {
                previousCorrect = nil; streak = 0
                // A dual-cloze offer is selected by grammar, not vocabulary.
                // Off-target evidence is scored normally but cannot move the
                // independent vocabulary route to grammar's selected band.
                guard allowRebase else { return }
                target = actual
            }
            let passed = correct == answered
            streak = previousCorrect == passed ? streak + 1 : 1
            previousCorrect = passed
            if streak >= 2 {
                target = min(6, max(minimumBand, target + (passed ? 1 : -1)))
                previousCorrect = nil; streak = 0
            }
        }
    }

    // Adapt difficulty within a fixed section budget. Convergence in one
    // skill must never remove another skill from the session.
    final class AdaptiveStepper {
        /// A same-size draft can still be unreplayable (bank change, unknown
        /// routing version, missing proof or wrong item order). A new attempt
        /// must not replace its stored bytes merely because its input fits.
        static func permitsFreshStart(replacing stored: PracticeDraft?, payload: DiagnosticPayload?) -> Bool {
            guard let payload else { return false }
            guard let stored else { return true }
            return AdaptiveStepper(payload: payload, draft: stored) != nil
        }

        private let payload: DiagnosticPayload
        let mode: DiagnosticMode
        private let anchor: DiagnosticAnchor?
        private let routingVersion: Int?
        private let quickPrefixCount: Int?
        private var grammarRoute: DirectionalBand
        private var vocabularyRoute: DirectionalBand
        // Lazily seeded from the actual grammar trajectory at the audio boundary.
        // This is selection state, not a scored listening level or proficiency.
        private var listeningRoute: DirectionalBand?
        private var answeredIds = Set<String>()
        private var responses: [DiagnosticRecordedResponse] = []
        private let grammarIrt = GrammarIrtEstimator()
        private let vocabBayes = VocabBayesianEstimator()
        private(set) var listeningSkipped = false
        private var usesSectionedBudget: Bool { routingVersion == 3 || routingVersion == 4 }
        private var usesProgressiveListening: Bool { routingVersion == 4 && mode == .full }
        private var isDirectional: Bool { routingVersion == 2 || usesSectionedBudget }
        private var vocabularyStart: Int { mode == .quick ? 4 : 12 }
        private var listeningStart: Int { usesSectionedBudget ? 22 : 20 }
        var totalTargetItems: Int { mode == .quick ? 9 : (usesSectionedBudget ? 28 : 23) }

        // A missing pool item is not evidence of completion in v3/v4.
        func canFinish(skipListening: Bool) -> Bool {
            guard routingVersion != 4 || mode == .full else { return false }
            guard usesSectionedBudget else { return skipListening || nextItem() == nil }
            if skipListening {
                return mode == .full && responses.count >= listeningStart &&
                    responses.count < totalTargetItems &&
                    listeningSkipped
            }
            return responses.count == totalTargetItems
        }

        convenience init(payload: DiagnosticPayload, mode: DiagnosticMode, anchor: DiagnosticAnchor? = .basics,
                         routingVersion: Int? = 3) {
            self.init(payload: payload, mode: mode, anchor: anchor, routingVersion: routingVersion, quickPrefixCount: nil)
        }

        private init(payload: DiagnosticPayload, mode: DiagnosticMode, anchor: DiagnosticAnchor?,
                     routingVersion: Int?, quickPrefixCount: Int?) {
            self.payload = payload
            self.mode = mode
            self.anchor = anchor
            self.routingVersion = routingVersion
            self.quickPrefixCount = quickPrefixCount
            grammarRoute = DirectionalBand((anchor ?? .basics).startBand)
            vocabularyRoute = DirectionalBand((anchor ?? .basics).startBand)
        }

        convenience init?(payload: DiagnosticPayload, draft: PracticeDraft) {
            guard payload.fingerprint == draft.fingerprint,
                  DiagnosticPlacementInputBudget.admits(draft),
                  draft.routingVersion == nil || draft.routingVersion == 1 || draft.routingVersion == 2 ||
                  draft.routingVersion == 3 || draft.routingVersion == 4 else { return nil }
            if let prefix = draft.quickPrefixCount {
                guard draft.mode == .full, draft.routingVersion == 3 || draft.routingVersion == 4, prefix == 9,
                      draft.responses.count >= prefix else { return nil }
                let quickDraft = PracticeDraft(fingerprint: draft.fingerprint, mode: .quick,
                    responses: Array(draft.responses.prefix(prefix)), anchor: draft.anchor, routingVersion: 3)
                guard let quick = AdaptiveStepper(payload: payload, draft: quickDraft),
                      quick.canFinish(skipListening: false) else { return nil }
            }
            self.init(payload: payload, mode: draft.mode, anchor: draft.anchor,
                      routingVersion: draft.routingVersion, quickPrefixCount: draft.quickPrefixCount)
            for response in draft.responses {
                guard let item = nextItem(), item.id == response.itemId else { return nil }
                let previousCount = responses.count
                submitResponse(item: item, response: response)
                guard responses.count == previousCount + 1 else { return nil }
            }
        }

        var draft: PracticeDraft {
            PracticeDraft(fingerprint: payload.fingerprint, mode: mode, responses: responses, anchor: anchor,
                          routingVersion: routingVersion, quickPrefixCount: quickPrefixCount)
        }

        /// Only a complete v3 Quick session with its exact freshly saved
        /// report can supply a continuation prefix. Old aggregate reports
        /// cannot invent item identity or learning evidence.
        var canContinueQuick: Bool {
            mode == .quick && routingVersion == 3 && quickPrefixCount == nil &&
                canFinish(skipListening: false)
        }

        func continuation(matching report: DiagnosticReport) -> AdaptiveStepper? {
            guard canContinueQuick,
                  DiagnosticPlacementEngine.evaluate(payload: payload, mode: .quick,
                      responses: responses, skipListening: false) == report else { return nil }
            // The verified Quick prefix and remaining grammar/vocabulary
            // order remain identical; newly created Full uses progressive audio.
            // Already persisted v3 Full drafts continue their historical order.
            let fullDraft = PracticeDraft(fingerprint: payload.fingerprint, mode: .full,
                responses: responses, anchor: anchor, routingVersion: 4, quickPrefixCount: responses.count)
            return AdaptiveStepper(payload: payload, draft: fullDraft)
        }

        private func grammarOrdinal(at step: Int) -> Int? {
            if quickPrefixCount == 9 {
                if step < 4 { return step }
                // Quick already offered 5 vocabulary probes, then finish
                // remaining grammar before the remaining vocabulary block.
                if step >= 9 && step < 17 { return step - 5 }
                return nil
            }
            return step < vocabularyStart ? step : nil
        }

        func skipListening() {
            if case .listening? = nextItem() { listeningSkipped = true }
        }

        func recordedResponses() -> [DiagnosticRecordedResponse] { responses }

        func nextItem() -> DiagnosticItemKind? {
            let step = responses.count
            guard step < totalTargetItems, !listeningSkipped,
                  routingVersion != 4 || mode == .full else { return nil }
            let grammarOrdinal = grammarOrdinal(at: step)
            let pool: [DiagnosticItemKind]
            if step >= listeningStart {
                pool = payload.listeningItems.map(DiagnosticItemKind.listening)
            } else if grammarOrdinal == nil {
                pool = payload.examVocabProbes.map(DiagnosticItemKind.vocabProbe)
            } else if grammarOrdinal.map({ $0 % 3 == 2 }) == true {
                pool = payload.morphologyItems.map(DiagnosticItemKind.morphology)
            } else {
                pool = payload.dualClozeItems.map(DiagnosticItemKind.dualCloze)
            }
            let available = pool.filter { !answeredIds.contains($0.id) }
            if usesProgressiveListening, step >= listeningStart {
                // Only A1–C2 audio exists. Choose the nearest unused band and
                // retain canonical bank order for ties. Selection adds no score.
                let target = listeningRoute?.target ?? min(6, max(1, grammarRoute.target))
                return available.filter { (1...6).contains($0.band) }.min {
                    abs($0.band - target) < abs($1.band - target)
                }
            }
            if isDirectional, step < listeningStart {
                if let grammarOrdinal {
                    // Preserve the planned grammar type first, then use another
                    // unused grammar item at the same band rather than force
                    // a band change just because the preferred type is sparse.
                    let alternate = grammarOrdinal % 3 == 2
                        ? payload.dualClozeItems.map(DiagnosticItemKind.dualCloze)
                        : payload.morphologyItems.map(DiagnosticItemKind.morphology)
                    let combined = available + alternate.filter { !answeredIds.contains($0.id) }
                    return combined.min { abs($0.band - grammarRoute.target) < abs($1.band - grammarRoute.target) }
                }
                return available.min { abs($0.band - vocabularyRoute.target) < abs($1.band - vocabularyRoute.target) }
            }
            if step == 0, let anchor {
                return available.min { abs($0.band - anchor.startBand) < abs($1.band - anchor.startBand) }
            }
            if step < vocabularyStart {
                return available.max { grammarIrt.fisherInformation(band: $0.band) < grammarIrt.fisherInformation(band: $1.band) }
            }
            let target = step >= listeningStart ? 3.0 : vocabBayes.expectedBand()
            return available.min { abs(Double($0.band) - target) < abs(Double($1.band) - target) }
        }

        func submitResponse(item: DiagnosticItemKind, response: DiagnosticRecordedResponse) {
            guard DiagnosticPlacementInputBudget.admits(response),
                  item.id == response.itemId, let expected = nextItem(), expected.id == item.id else { return }
            // V4 uses the actual selected bank item for routing even if a
            // caller supplied another object with the same identifier.
            let routedItem = usesProgressiveListening ? expected : item
            answeredIds.insert(item.id)
            responses.append(response)
            let observation = DiagnosticPlacementEngine.evaluate(payload: payload, mode: mode,
                                                               responses: [response], skipListening: false)
            if isDirectional {
                switch routedItem {
                case .dualCloze:
                    grammarRoute.observe(actualBand: routedItem.band, answered: observation.grammar.answered,
                                         correct: observation.grammar.correct)
                    vocabularyRoute.observe(actualBand: routedItem.band, answered: observation.vocabulary.answered,
                                            correct: observation.vocabulary.correct, allowRebase: false)
                case .morphology:
                    grammarRoute.observe(actualBand: routedItem.band, answered: observation.grammar.answered,
                                         correct: observation.grammar.correct)
                case .vocabProbe:
                    vocabularyRoute.observe(actualBand: routedItem.band, answered: observation.vocabulary.answered,
                                            correct: observation.vocabulary.correct)
                case .listening:
                    if usesProgressiveListening {
                        var route = listeningRoute ?? DirectionalBand(grammarRoute.target, minimumBand: 1)
                        // evaluate() admits only the exact bank/item/audio
                        // completion stamp. Blank or unverified input breaks a
                        // streak without changing the route or adding evidence.
                        route.observe(actualBand: routedItem.band, answered: observation.listening.answered,
                                      correct: observation.listening.correct)
                        listeningRoute = route
                    }
                }
            }
            if observation.grammar.answered > 0 {
                grammarIrt.update(band: routedItem.band, correct: observation.grammar.correct == 1)
            }
            if observation.vocabulary.answered > 0 {
                vocabBayes.update(band: routedItem.band, correct: observation.vocabulary.correct == 1)
            }
        }
    }
}
