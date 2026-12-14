import Foundation

enum DiagnosticMode: String {
    case quick = "QUICK"
    case full = "FULL"
}

enum DiagnosticAnchor: String, CaseIterable, Identifiable {
    case starter
    case basics
    case intermediate
    case advanced

    var id: String { rawValue }

    var label: String {
        switch self {
        case .starter: return "Just starting (A0)"
        case .basics: return "Basics (A1–A2)"
        case .intermediate: return "Intermediate (B1–B2)"
        case .advanced: return "Advanced / IELTS 7+ (B2–C1)"
        }
    }

    var startBand: Int {
        switch self {
        case .starter: return 0
        case .basics: return 1
        case .intermediate: return 3
        case .advanced: return 4
        }
    }
}

enum DiagnosticFieldStatus: String {
    case strong = "STRONG"
    case needsReview = "NEEDS_REVIEW"
    case weakPoint = "WEAK_POINT"
    case assumedMastered = "ASSUMED_MASTERED"
    case notTested = "NOT_TESTED"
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
        switch languageCode.lowercased() {
        case "tg": return cueTg.isEmpty ? cueEn : cueTg
        case "ru": return cueRu.isEmpty ? cueEn : cueRu
        case "uz": return cueUz.isEmpty ? cueEn : cueUz
        default: return cueEn.isEmpty ? cueTg : cueEn
        }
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
        switch languageCode.lowercased() {
        case "tg": return cueTg
        case "ru": return cueRu
        case "uz": return cueUz
        default: return cueTg.isEmpty ? cueRu : cueTg
        }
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
        switch languageCode.lowercased() {
        case "tg": return cueTg
        case "ru": return cueRu
        case "uz": return cueUz
        default: return cueTg.isEmpty ? cueRu : cueTg
        }
    }
}

struct DiagnosticPayload {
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

struct DiagnosticRecordedResponse: Hashable {
    let itemId: String
    var singleInput: String = ""
    var blankInputs: [String] = []
}

struct DiagnosticFieldAssessment: Identifiable {
    let field: DiagnosticGrammarField
    let correct: Int
    let total: Int
    let status: DiagnosticFieldStatus
    var id: String { field.id }
}

struct DiagnosticReport {
    let grammarLevel: CefrLevel
    let vocabLevel: CefrLevel
    let listeningLevel: CefrLevel?
    let listeningSkipped: Bool
    let ieltsHigh: Bool
    let highCeilingReached: Bool
    let fieldAssessments: [DiagnosticFieldAssessment]
    let weakFields: [String]
    let weakGrammarUnitIds: [String]
    let testedOutGrammarUnitIds: [String]
    let vocabFloorRank: Int

    var grammarHeadline: String {
        grammarLevel >= .c1 ? "Wide Grammar Command (\(grammarLevel.rawValue))" : "\(grammarLevel.rawValue) · Grammar Foundation"
    }

    var vocabHeadline: String {
        ieltsHigh ? "High / Exam-Level Vocabulary (IELTS & TOEFL breadth)" : "\(vocabLevel.rawValue) · Vocabulary Breadth"
    }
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
        return DiagnosticPayload(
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
    static func evaluate(
        payload: DiagnosticPayload,
        mode: DiagnosticMode,
        responses: [DiagnosticRecordedResponse],
        skipListening: Bool
    ) -> DiagnosticReport {
        var gCorrect = Array(repeating: 0, count: 7)
        var gTotal = Array(repeating: 0, count: 7)
        var vCorrect = Array(repeating: 0, count: 7)
        var vTotal = Array(repeating: 0, count: 7)
        var lCorrect = Array(repeating: 0, count: 7)
        var lTotal = Array(repeating: 0, count: 7)
        var fieldCorrect: [String: Int] = [:]
        var fieldTotal: [String: Int] = [:]
        var examCorrect = 0
        var examTotal = 0

        for resp in responses {
            if let it = payload.dualById[resp.itemId] {
                let band = DiagnosticBand.band(for: it.level)
                for (idx, blank) in it.blanks.enumerated() {
                    let ans = idx < resp.blankInputs.count ? resp.blankInputs[idx] : ""
                    let ok = DiagnosticAnswerGrader.gradeBlank(ans, accepted: blank.accepted, typoTolerance: blank.typoTolerance)
                    if blank.role == "grammar" {
                        gTotal[band] += 1
                        if ok { gCorrect[band] += 1 }
                        if let fid = blank.fieldId {
                            fieldTotal[fid, default: 0] += 1
                            if ok { fieldCorrect[fid, default: 0] += 1 }
                        }
                    } else {
                        vTotal[band] += 1
                        if ok { vCorrect[band] += 1 }
                        if !blank.examTags.isEmpty {
                            examTotal += 1
                            if ok { examCorrect += 1 }
                        }
                    }
                }
            } else if let it = payload.morphById[resp.itemId] {
                let band = DiagnosticBand.band(for: it.level)
                let ok = DiagnosticAnswerGrader.gradeBlank(resp.singleInput, accepted: it.accepted, typoTolerance: false)
                gTotal[band] += 1
                if ok { gCorrect[band] += 1 }
                fieldTotal[it.fieldId, default: 0] += 1
                if ok { fieldCorrect[it.fieldId, default: 0] += 1 }
            } else if let it = payload.vocabById[resp.itemId] {
                let band = DiagnosticBand.band(for: it.level)
                let ok = DiagnosticAnswerGrader.gradeBlank(resp.singleInput, accepted: it.accepted, typoTolerance: it.typoTolerance)
                vTotal[band] += 1
                if ok { vCorrect[band] += 1 }
                if !it.examTags.isEmpty {
                    examTotal += 1
                    if ok { examCorrect += 1 }
                }
            } else if let it = payload.listeningById[resp.itemId] {
                let band = DiagnosticBand.band(for: it.level)
                let ok = DiagnosticAnswerGrader.gradeBlank(resp.singleInput, accepted: it.accepted, typoTolerance: true)
                lTotal[band] += 1
                if ok { lCorrect[band] += 1 }
            }
        }

        func highestPassedBand(_ correct: [Int], _ total: [Int]) -> Int {
            var highest = 0
            for b in 0...6 {
                let t = total[b]
                if t == 0 { continue }
                let c = correct[b]
                let threshold = (b >= 5 && t >= 2) ? 0.6 : 0.5
                if c > 0 && Double(c) / Double(t) >= threshold {
                    highest = b
                }
            }
            return highest
        }

        let gBand = highestPassedBand(gCorrect, gTotal)
        let vBand = highestPassedBand(vCorrect, vTotal)
        let listenCount = lTotal.reduce(0, +)
        let actuallySkipped = skipListening || listenCount == 0
        let listeningLevel: CefrLevel? = actuallySkipped ? nil : DiagnosticBand.cefr(for: max(1, highestPassedBand(lCorrect, lTotal)))

        let ieltsHigh = (examTotal >= 3 && Double(examCorrect) / Double(examTotal) >= 0.75) || (vBand >= 5 && examCorrect >= 2)
        let highCeiling = gBand >= 5 || vBand >= 5

        var assessments: [DiagnosticFieldAssessment] = []
        var weakFields: [String] = []
        var weakUnits: [String] = []
        var testedOutUnits: [String] = []

        for field in payload.grammarFields {
            let c = fieldCorrect[field.id] ?? 0
            let t = fieldTotal[field.id] ?? 0
            let status: DiagnosticFieldStatus
            if t > 0 {
                let ratio = Double(c) / Double(t)
                if c == t || (t >= 3 && ratio >= 0.75) {
                    status = .strong
                } else if ratio >= 0.50 {
                    status = .needsReview
                } else {
                    status = .weakPoint
                }
            } else if mode == .full && gBand >= 2 && field.maxBand < gBand {
                status = .assumedMastered
            } else {
                status = .notTested
            }
            assessments.append(DiagnosticFieldAssessment(field: field, correct: c, total: t, status: status))
            if status == .weakPoint {
                weakFields.append(field.id)
                weakUnits.append(contentsOf: field.units.filter {
                    DiagnosticBand.band(for: String($0.split(separator: "-").first ?? "A0")) <= max(1, gBand)
                })
            } else if status == .strong || status == .assumedMastered {
                testedOutUnits.append(contentsOf: field.units.filter {
                    DiagnosticBand.band(for: String($0.split(separator: "-").first ?? "A0")) < gBand
                })
            }
        }

        let vocabCefr = DiagnosticBand.cefr(for: vBand)
        let floorRank: Int
        switch vocabCefr {
        case .a0: floorRank = 1
        case .a1: floorRank = 250
        case .a2: floorRank = 800
        case .b1: floorRank = 1800
        case .b2: floorRank = 3200
        case .c1: floorRank = 5000
        case .c2: floorRank = 6500
        }

        return DiagnosticReport(
            grammarLevel: DiagnosticBand.cefr(for: gBand),
            vocabLevel: vocabCefr,
            listeningLevel: listeningLevel,
            listeningSkipped: actuallySkipped,
            ieltsHigh: ieltsHigh,
            highCeilingReached: highCeiling,
            fieldAssessments: assessments,
            weakFields: weakFields,
            weakGrammarUnitIds: Array(Set(weakUnits)),
            testedOutGrammarUnitIds: Array(Set(testedOutUnits)),
            vocabFloorRank: floorRank
        )
    }

    final class AdaptiveStepper {
        private let payload: DiagnosticPayload
        let mode: DiagnosticMode
        private var answeredIds: Set<String>
        private var responses: [DiagnosticRecordedResponse]
        private var currentBand: Int
        private var consecutiveCorrect = 0
        private var pendingSlipBand: Int?
        private var stepsTaken = 0
        private var listeningSkipped = false

        var totalTargetItems: Int { mode == .quick ? 9 : 26 }

        init(
            payload: DiagnosticPayload,
            mode: DiagnosticMode,
            anchor: DiagnosticAnchor,
            initialResponses: [DiagnosticRecordedResponse] = []
        ) {
            self.payload = payload
            self.mode = mode
            self.answeredIds = Set(initialResponses.map(\.itemId))
            self.responses = initialResponses
            self.currentBand = max(0, min(6, anchor.startBand))
        }

        func skipListening() { listeningSkipped = true }
        func recordedResponses() -> [DiagnosticRecordedResponse] { responses }

        func nextItem() -> DiagnosticItemKind? {
            guard stepsTaken < totalTargetItems else { return nil }
            let wantVocab = mode == .quick ? (stepsTaken >= 4) : (stepsTaken >= 12 && stepsTaken <= 19)
            let wantListening = mode == .full && !listeningSkipped && stepsTaken >= 20

            let candidates: [DiagnosticItemKind]
            if wantListening {
                candidates = payload.listeningItems.map(DiagnosticItemKind.listening)
            } else if wantVocab {
                candidates = payload.examVocabProbes.map(DiagnosticItemKind.vocabProbe)
            } else if stepsTaken % 3 == 2 {
                candidates = payload.morphologyItems.map(DiagnosticItemKind.morphology)
            } else {
                candidates = payload.dualClozeItems.map(DiagnosticItemKind.dualCloze)
            }

            let unused = candidates.filter { !answeredIds.contains($0.id) }
            if unused.isEmpty {
                let fallback = (payload.dualClozeItems.map(DiagnosticItemKind.dualCloze)
                    + payload.morphologyItems.map(DiagnosticItemKind.morphology)
                    + payload.examVocabProbes.map(DiagnosticItemKind.vocabProbe))
                    .filter { !answeredIds.contains($0.id) }
                return fallback.min { abs($0.band - currentBand) < abs($1.band - currentBand) }
            }
            return unused.min { abs($0.band - currentBand) < abs($1.band - currentBand) }
        }

        func submitResponse(item: DiagnosticItemKind, response: DiagnosticRecordedResponse) {
            answeredIds.insert(item.id)
            responses.append(response)
            stepsTaken += 1

            let ok: Bool
            switch item {
            case .dualCloze(let x):
                ok = x.blanks.indices.allSatisfy { idx in
                    let b = x.blanks[idx]
                    let input = idx < response.blankInputs.count ? response.blankInputs[idx] : ""
                    return DiagnosticAnswerGrader.gradeBlank(input, accepted: b.accepted, typoTolerance: b.typoTolerance)
                }
            case .morphology(let x):
                ok = DiagnosticAnswerGrader.gradeBlank(response.singleInput, accepted: x.accepted, typoTolerance: false)
            case .vocabProbe(let x):
                ok = DiagnosticAnswerGrader.gradeBlank(response.singleInput, accepted: x.accepted, typoTolerance: x.typoTolerance)
            case .listening(let x):
                ok = DiagnosticAnswerGrader.gradeBlank(response.singleInput, accepted: x.accepted, typoTolerance: true)
            }

            if ok {
                pendingSlipBand = nil
                consecutiveCorrect += 1
                if consecutiveCorrect >= 2 || (item.band == 4 && stepsTaken <= 4) {
                    currentBand = min(6, currentBand + 1)
                    consecutiveCorrect = 0
                }
            } else {
                consecutiveCorrect = 0
                if pendingSlipBand == nil && currentBand > 0 {
                    pendingSlipBand = currentBand
                } else {
                    pendingSlipBand = nil
                    currentBand = max(0, currentBand - 1)
                }
            }
        }
    }
}
