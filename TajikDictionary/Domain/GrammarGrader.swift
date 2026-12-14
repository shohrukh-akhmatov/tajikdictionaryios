import Foundation

struct GrammarGradeResult {
    let isCorrect: Bool
    let feedback: String?
    let expectedDisplay: String
    let isSelfCheck: Bool
    let wordCount: Int

    init(
        isCorrect: Bool,
        feedback: String? = nil,
        expectedDisplay: String = "",
        isSelfCheck: Bool = false,
        wordCount: Int = 0
    ) {
        self.isCorrect = isCorrect
        self.feedback = feedback
        self.expectedDisplay = expectedDisplay
        self.isSelfCheck = isSelfCheck
        self.wordCount = wordCount
    }
}

/// Deterministic cross-platform grader for all 8 grammar item types (`spec/grammar_grader_vectors.json`).
enum GrammarGrader {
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
        let parts = cleaned.split(whereSeparator: { $0.isWhitespace })
        return parts.joined(separator: " ").lowercased()
    }

    static func grade(
        item: GrammarItem,
        textInput: String = "",
        blankInputs: [String] = [],
        pairInputs: [(String, String)] = []
    ) -> GrammarGradeResult {
        switch item.type {
        case .mcq:
            let expected = item.answer ?? ""
            let ok = !expected.isEmpty && normalize(textInput) == normalize(expected)
            let distractorMsg = ok ? nil : item.distractorFeedback.first(where: { normalize($0.key) == normalize(textInput) })?.value
            return GrammarGradeResult(
                isCorrect: ok,
                feedback: distractorMsg ?? item.feedback,
                expectedDisplay: expected
            )

        case .trueFalse:
            let expected = item.boolAnswer ?? false
            let norm = normalize(textInput)
            let parsed: Bool?
            switch norm {
            case "true", "t", "1", "yes": parsed = true
            case "false", "f", "0", "no": parsed = false
            default: parsed = nil
            }
            return GrammarGradeResult(
                isCorrect: parsed == expected,
                feedback: item.feedback,
                expectedDisplay: expected ? "True" : "False"
            )

        case .match:
            struct PairKey: Hashable { let l: String; let r: String }
            let expectedPairs = Set(item.pairs.map { PairKey(l: normalize($0.left), r: normalize($0.right)) })
            let actualPairs = Set(pairInputs.map { PairKey(l: normalize($0.0), r: normalize($0.1)) })
            let ok = !expectedPairs.isEmpty && pairInputs.count == item.pairs.count && actualPairs == expectedPairs
            return GrammarGradeResult(
                isCorrect: ok,
                feedback: item.feedback,
                expectedDisplay: item.pairs.map { "\($0.left) → \($0.right)" }.joined(separator: " · ")
            )

        case .gapFill:
            let ok = !item.blanks.isEmpty &&
                blankInputs.count == item.blanks.count &&
                zip(item.blanks, blankInputs).allSatisfy { accepted, raw in
                    let norm = normalize(raw)
                    return accepted.contains { normalize($0) == norm }
                }
            return GrammarGradeResult(
                isCorrect: ok,
                feedback: item.feedback,
                expectedDisplay: item.blanks.compactMap(\.first).joined(separator: " / ")
            )

        case .transform, .orderWords, .errorCorrection:
            let norm = normalize(textInput)
            let ok = !norm.isEmpty && item.answers.contains { normalize($0) == norm }
            return GrammarGradeResult(
                isCorrect: ok,
                feedback: item.feedback,
                expectedDisplay: item.answers.first ?? ""
            )

        case .freeWrite:
            let words = textInput.split(whereSeparator: { $0.isWhitespace }).count
            return GrammarGradeResult(
                isCorrect: words >= item.minWords,
                feedback: item.feedback,
                expectedDisplay: item.modelAnswers.first ?? "",
                isSelfCheck: true,
                wordCount: words
            )
        }
    }

    static func hint(item: GrammarItem, tier: Int) -> String {
        let primaryAnswer: String = {
            switch item.type {
            case .mcq: return item.answer ?? ""
            case .trueFalse: return (item.boolAnswer == true) ? "True" : "False"
            case .match: return item.pairs.first.map { "\($0.left) → \($0.right)" } ?? ""
            case .gapFill: return item.blanks.compactMap(\.first).joined(separator: ", ")
            case .transform, .orderWords, .errorCorrection: return item.answers.first ?? ""
            case .freeWrite: return item.modelAnswers.first ?? ""
            }
        }()

        switch max(1, min(3, tier)) {
        case 1:
            switch item.type {
            case .freeWrite:
                if !item.focus.isEmpty {
                    return "Try including: \(item.focus.joined(separator: ", "))"
                }
                return "Aim for at least \(item.minWords) words."
            case .errorCorrection:
                if let err = item.error { return "Check the word \"\(err)\"." }
                return "Look closely at verb agreement or word order."
            case .orderWords:
                let firstWord = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                return "Starts with: \"\(firstWord)\""
            default:
                let words = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if let firstChar = words.first?.first {
                    return "Starts with \"\(firstChar)…\" (\(words.count) word\(words.count == 1 ? "" : "s"))"
                }
                return item.feedback ?? "Think about the rule in Meaning & Use."
            }
        case 2:
            if let fb = item.feedback, !fb.isEmpty { return fb }
            let firstWord = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            return "First word: \"\(firstWord)\""
        default:
            return primaryAnswer
        }
    }
}
