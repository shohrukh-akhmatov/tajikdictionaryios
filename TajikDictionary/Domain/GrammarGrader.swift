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

    /// Tile-built punctuation can have an artificial separating space.
    /// Only the order-word input path receives this punctuation treatment.
    static func orderWordsDisplay(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+([,;])(?=\s|$)"#, with: "$1", options: .regularExpression)
    }

    private static func normalizeOrderWords(_ text: String) -> String {
        normalize(text).replacingOccurrences(of: #"\s+([,;])(?=\s|$)"#, with: "$1", options: .regularExpression)
    }

    private static func matchesOrderWords(item: GrammarItem, textInput: String) -> Bool {
        let actual = normalizeOrderWords(textInput)
        guard !actual.isEmpty else { return false }
        let commaAvailable = item.tokens.contains { $0.contains(",") }
        return item.answers.contains { answer in
            if normalizeOrderWords(answer) == actual { return true }
            // A required comma cannot be constructed if no authored tile has
            // a comma. Omit only expected commas; never strip input punctuation.
            guard !item.tokens.isEmpty, !commaAvailable, !actual.contains(",") else { return false }
            // Only separator commas with following whitespace are optional
            // when unavailable; never merge a lexical token such as 1,000.
            let omitted = answer.replacingOccurrences(of: #",(?=\s)"#, with: "", options: .regularExpression)
            return omitted != answer && normalizeOrderWords(omitted) == actual
        }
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

        case .orderWords:
            return GrammarGradeResult(
                isCorrect: matchesOrderWords(item: item, textInput: textInput),
                feedback: item.feedback,
                expectedDisplay: item.answers.first ?? ""
            )

        case .transform, .errorCorrection:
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

    static func hint(item: GrammarItem, tier: Int, localizedPresentation: Bool = false) -> String {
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
                    return (localizedPresentation ? AppLanguage.localized("Try including: \(item.focus.joined(separator: ", "))") : "Try including: \(item.focus.joined(separator: ", "))")
                }
                return (localizedPresentation ? AppLanguage.localized("Aim for at least \(item.minWords) words.") : "Aim for at least \(item.minWords) words.")
            case .errorCorrection:
                if let err = item.error { return (localizedPresentation ? AppLanguage.localized("Check the word \"\(err)\".") : "Check the word \"\(err)\".") }
                return (localizedPresentation ? AppLanguage.localized("Look closely at verb agreement or word order.") : "Look closely at verb agreement or word order.")
            case .orderWords:
                let firstWord = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                return (localizedPresentation ? AppLanguage.localized("Starts with: \"\(firstWord)\"") : "Starts with: \"\(firstWord)\"")
            default:
                let words = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if let firstChar = words.first?.first {
                    if localizedPresentation {
                        return AppLanguage.localized("Starts with \"\(String(firstChar))…\" · Word count: \(words.count)")
                    }
                    return "Starts with \"\(firstChar)…\" (\(words.count) word\(words.count == 1 ? "" : "s"))"
                }
                return item.feedback ?? (localizedPresentation ? AppLanguage.localized("Think about the rule in Meaning & Use.") : "Think about the rule in Meaning & Use.")
            }
        case 2:
            if let fb = item.feedback, !fb.isEmpty { return fb }
            let firstWord = primaryAnswer.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            return (localizedPresentation ? AppLanguage.localized("First word: \"\(firstWord)\"") : "First word: \"\(firstWord)\"")
        default:
            return primaryAnswer
        }
    }
}
