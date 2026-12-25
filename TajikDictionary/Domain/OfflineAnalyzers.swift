import Foundation
import HarperBridge

struct WritingGrammarIssue: Identifiable, Equatable, Sendable {
    let id: String
    let snippet: String
    let suggestion: String
    let explanation: String
    let grammarTopicId: String

    // Harper supplies the actual English correction; only the UI prefix is localized.
    // Keep stored/compared analyzer output and the proposed correction unchanged.
    var localizedSuggestion: String {
        let prefix = "Try: "
        guard suggestion.hasPrefix(prefix) else { return suggestion }
        return AppLanguage.localized("Try: \(String(suggestion.dropFirst(prefix.count)))")
    }
}

struct WritingAnalysisResult: Equatable, Sendable {
    let wordCount: Int
    let sentenceCount: Int
    let scoreOutOfTen: Double
    let usedDueWords: [String]
    let usedTargetWords: [String]
    let issues: [WritingGrammarIssue]
    let summary: String
}

/// Deterministic offline L1-interference and synthesis evaluator for Writing Studio.
enum WritingAnalyzer {
    private struct PatternRule {
        let id: String
        let regex: String
        let suggestion: String
        let explanation: String
        let topicId: String
    }

    private static let rules: [PatternRule] = [
        PatternRule(
            id: "sv_i_goes",
            regex: #"\bI\s+(goes|is|has)\b"#,
            suggestion: "Use base verb with 'I' (e.g. 'I go', 'I am', 'I have').",
            explanation: "With the subject pronoun 'I', English uses 'am/have' or the base verb without '-s'.",
            topicId: "A1-U01-T01"
        ),
        PatternRule(
            id: "sv_3sg_base",
            regex: #"(?<!does )(?<!did )(?<!can )(?<!will )(?<!should )(?<!would )(?<!could )(?<!yesterday )(?<!yesterday, )\b(he|she|it)\s+(go|have|do|make|need|want|like|work)\b"#,
            suggestion: "Add '-s/-es' for he/she/it in Present Simple (e.g. 'he goes', 'she has').",
            explanation: "Third-person singular subjects in Present Simple require '-s', '-es', or 'has/does'.",
            topicId: "A1-U02-T01"
        ),
        PatternRule(
            id: "double_past_did",
            regex: #"\bdid(?:n['’]t|\s+not)?\s+(?:(?:I|you|he|she|we|they)\s+)?(went|came|saw|ate|had|made|took|gave|spoke|wrote)\b"#,
            suggestion: "Use 'did' + base verb (e.g. 'did go', 'did see').",
            explanation: "After auxiliary 'did', always use the bare infinitive instead of a second past form.",
            topicId: "A1-U06-T01"
        ),
        PatternRule(
            id: "double_comparative",
            regex: #"\bmore\s+(better|faster|bigger|smaller|easier|harder|older|younger)\b"#,
            suggestion: "Drop 'more' before short comparatives ending in '-er' (e.g. 'better', 'faster').",
            explanation: "Do not combine 'more' with an '-er' or irregular comparative form.",
            topicId: "A2-U04-T01"
        ),
        PatternRule(
            id: "copula_agree",
            regex: #"\b(I am|you are|he is|she is|we are|they are)\s+agree\b"#,
            suggestion: "Use 'I agree' instead of 'I am agree'.",
            explanation: "'Agree' is an ordinary verb in English, not an adjective, so omit 'be'.",
            topicId: "A1-U02-T01"
        ),
        PatternRule(
            id: "missing_article_place",
            regex: #"\b(to|at|in)\s+(market|station|airport|office|city)\b"#,
            suggestion: "Include an article or determiner (e.g. 'to the market', 'at a station').",
            explanation: "Singular countable nouns in English usually need 'the', 'a/an', or 'my/this'.",
            topicId: "A1-U03-T01"
        ),
        PatternRule(
            id: "since_duration",
            regex: #"\bsince\s+\d+\s+(year|years|month|months|week|weeks|day|days)\b"#,
            suggestion: "Use 'for' with a duration (e.g. 'for 2 years') and 'since' with a starting point.",
            explanation: "Tajik/Russian learners often transfer 'since' for lengths of time; English uses 'for + duration'.",
            topicId: "A2-U06-T01"
        ),
        PatternRule(
            id: "yesterday_go",
            regex: #"\byesterday,?\s+(I|you|he|she|we|they)\s+go(es)?\b|\b(I|you|he|she|we|they)\s+go(es)?\s+(to\s+[\p{L} ]+?)?yesterday\b"#,
            suggestion: "Use “went” for a completed trip yesterday.",
            explanation: "The past tense of “go” is “went”.",
            topicId: "A1-U06-T01"
        ),
        PatternRule(
            id: "be_agreement",
            regex: #"\b(you|we|they)\s+(is|am)\b|\b(he|she|it)\s+(am|are)\b|\bI\s+are\b"#,
            suggestion: "Use “I am”, “he/she/it is” or “you/we/they are”.",
            explanation: "The present form of “be” agrees with the subject.",
            topicId: "A1-U01-T01"
        ),
        PatternRule(
            id: "modal_base",
            regex: #"\b(can|could|should|must|will|would)\s+(to\s+|goes\b|went\b|has\b|does\b|works\b|plays\b)"#,
            suggestion: "Use the base verb after a modal, for example “she can go”.",
            explanation: "Modal verbs take the infinitive without “to”.",
            topicId: "A1-U02-T01"
        ),
    ]

    static func analyzeAsync(
        text: String,
        dueWords: [String],
        targetWords: [String]
    ) async -> WritingAnalysisResult {
        await HarperGrammarChecker.runOnGrammarThread {
            analyze(text: text, dueWords: dueWords, targetWords: targetWords)
        }
    }

    static func analyze(
        text: String,
        dueWords: [String],
        targetWords: [String]
    ) -> WritingAnalysisResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let sentences = trimmed.components(separatedBy: CharacterSet(charactersIn: ".!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let loweredTokens = Set(
            trimmed.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )

        func matches(_ candidate: String) -> Bool {
            let clean = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty else { return false }
            if clean.contains(" ") {
                return trimmed.lowercased().contains(clean)
            }
            return loweredTokens.contains(clean)
        }

        let usedDue = dueWords.filter(matches)
        let usedTargets = targetWords.filter(matches)

        var issues: [WritingGrammarIssue] = []
        let nsText = trimmed as NSString
        for rule in rules {
            guard let rx = try? NSRegularExpression(pattern: rule.regex, options: [.caseInsensitive]) else { continue }
            let range = NSRange(location: 0, length: nsText.length)
            if let match = rx.firstMatch(in: trimmed, options: [], range: range) {
                let snippet = nsText.substring(with: match.range)
                issues.append(WritingGrammarIssue(
                    id: rule.id,
                    snippet: snippet,
                    suggestion: rule.suggestion,
                    explanation: rule.explanation,
                    grammarTopicId: rule.topicId
                ))
            }
        }

        if words.count >= 5, !trimmed.hasSuffix("."), !trimmed.hasSuffix("!"), !trimmed.hasSuffix("?") {
            issues.append(WritingGrammarIssue(
                id: "terminal_punct",
                snippet: String(trimmed.suffix(18)),
                suggestion: "End your final sentence with a period (.), question mark (?), or exclamation mark (!).",
                explanation: "Clear sentence boundaries make writing easier to read and score higher on punctuation.",
                grammarTopicId: "A1-U01-T01"
            ))
        }

        // Merge customized offline Harper (harper-core) grammar & spellcheck lints,
        // deduplicating against existing L1 rule snippets so each mistake appears once.
        let harperIssues = HarperGrammarChecker.check(trimmed)
        for h in harperIssues {
            let cand = h.snippet.lowercased()
            let overlapsExisting = !cand.isEmpty && issues.contains { existing in
                // The final-punctuation rule's snippet is context, not the
                // offending word. It must not suppress unrelated spelling or grammar.
                if existing.id == "terminal_punct", h.kind != "Punctuation" { return false }
                let ex = existing.snippet.lowercased()
                return !ex.isEmpty && (ex.contains(cand) || cand.contains(ex))
            }
            if overlapsExisting { continue }
            let topicId: String = if !h.topicId.isEmpty {
                h.topicId
            } else {
                switch h.kind {
                case "Spelling": ""
                case "Capitalization", "Punctuation": "A1-U01-T01"
                default: "A1-U02-T01"
                }
            }
            let suggestion = h.suggestion.isEmpty ? "" : "Try: \(h.suggestion)"
            issues.append(WritingGrammarIssue(
                id: h.id,
                snippet: h.snippet,
                suggestion: suggestion,
                explanation: h.explanation,
                grammarTopicId: topicId
            ))
        }

        let baseLengthScore: Double = switch words.count {
        case 0..<5: 3.0
        case 5..<15: 5.5
        case 15..<35: 7.5
        default: 8.5
        }
        let vocabBonus = min(1.5, Double(usedDue.count + usedTargets.count) * 0.4)
        let penalty = min(4.0, Double(issues.count) * 1.1)
        let rawScore = max(1.0, min(10.0, baseLengthScore + vocabBonus - penalty))
        let roundedScore = (rawScore * 10.0).rounded() / 10.0

        let dueSummary = dueWords.isEmpty
            ? "Target words used: \(usedTargets.count)/\(max(1, targetWords.count))."
            : "Due words integrated: \(usedDue.count)/\(dueWords.count) · Prompt targets: \(usedTargets.count)/\(max(1, targetWords.count))."
        let issueSummary = issues.isEmpty
            ? "No common L1 grammar slips detected."
            : "Detected \(issues.count) grammar/mechanics point\(issues.count == 1 ? "" : "s") to review."

        return WritingAnalysisResult(
            wordCount: words.count,
            sentenceCount: max(words.isEmpty ? 0 : 1, sentences.count),
            scoreOutOfTen: roundedScore,
            usedDueWords: usedDue,
            usedTargetWords: usedTargets,
            issues: issues,
            summary: "\(dueSummary) \(issueSummary)"
        )
    }
}

struct ExplainedSentenceToken: Identifiable, Equatable, Sendable {
    let id: String
    let word: String
    let normalized: String
    let pos: String
    let roleNote: String
    let grammarTopicId: String?
}

struct SentenceGrammarPattern: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let explanation: String
    let grammarTopicId: String
}

/// Deterministic offline sentence breakdown analyzer for Reader, Examples, and Dictation.
enum SentenceExplainerAnalyzer {
    private static let articles: Set<String> = ["a", "an", "the"]
    private static let pronouns: Set<String> = [
        "i", "you", "he", "she", "it", "we", "they", "me", "him", "her", "us", "them",
        "my", "your", "his", "its", "our", "their", "this", "that", "these", "those",
        "ман", "ту", "ӯ", "мо", "шумо", "онҳо", "я", "ты", "он", "она", "мы", "вы", "они",
    ]
    private static let modals: Set<String> = [
        "can", "could", "will", "would", "should", "shall", "may", "might", "must",
    ]
    private static let auxiliaries: Set<String> = [
        "am", "is", "are", "was", "were", "be", "been", "being",
        "do", "does", "did", "have", "has", "had",
        "аст", "ҳаст", "буд", "мешавад", "быть", "был", "была", "будет",
    ]
    private static let prepositions: Set<String> = [
        "in", "on", "at", "to", "from", "for", "with", "by", "of", "about", "under", "over", "between", "into", "after", "before",
        "ба", "дар", "аз", "бо", "то", "барои", "в", "на", "к", "от", "из", "с", "для", "по",
    ]
    private static let conjunctions: Set<String> = [
        "and", "but", "or", "so", "because", "although", "if", "when", "while", "that", "which", "who",
        "ва", "аммо", "ё", "ки", "агар", "и", "но", "или", "что", "если", "когда",
    ]
    private static let negations: Set<String> = ["not", "never", "no", "don't", "doesn't", "didn't", "can't", "won't", "не", "на", "нест"]

    static func analyze(sentence: String) -> (tokens: [ExplainedSentenceToken], patterns: [SentenceGrammarPattern]) {
        let rawWords = sentence
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        let stripSet = CharacterSet.punctuationCharacters.union(.symbols)
        var tokens: [ExplainedSentenceToken] = []
        var cleanSeq: [String] = []

        for (idx, raw) in rawWords.enumerated() {
            let clean = raw.trimmingCharacters(in: stripSet)
            guard !clean.isEmpty else { continue }
            let low = clean.lowercased()
            cleanSeq.append(low)

            let (pos, note, topic): (String, String, String?) = {
                if articles.contains(low) {
                    return ("det.", "Definite/indefinite article introducing a noun phrase", "A1-U03-T01")
                }
                if pronouns.contains(low) {
                    return ("pron.", "Pronoun or possessive determiner referring to a participant", "A1-U01-T01")
                }
                if modals.contains(low) {
                    return ("modal", "Modal auxiliary modifying possibility, obligation, or future time", "A2-U03-T01")
                }
                if auxiliaries.contains(low) {
                    return ("aux.", "Be/Do/Have auxiliary carrying tense, number, or aspect", "A1-U01-T01")
                }
                if prepositions.contains(low) {
                    return ("prep.", "Preposition showing place, direction, time, or relation", "A1-U04-T01")
                }
                if conjunctions.contains(low) {
                    return ("conj.", "Conjunction/clause linker connecting phrases or clauses", "A2-U05-T01")
                }
                if negations.contains(low) {
                    return ("neg.", "Negative marker inverting polarity of the verb phrase", "A1-U01-T02")
                }
                if low.hasSuffix("ing") && low.count > 4 {
                    return ("v-ing", "Continuous participle (-ing form)", "A1-U05-T01")
                }
                if low.hasSuffix("ed") && low.count > 4 {
                    return ("v-ed", "Past simple or past participle (-ed form)", "A1-U06-T01")
                }
                if low.hasSuffix("ly") && low.count > 4 {
                    return ("adv.", "Manner/degree adverb ending in -ly", "A2-U02-T01")
                }
                return ("lexeme", "Content word (tap or search to inspect full sense & translation)", nil)
            }()

            tokens.append(ExplainedSentenceToken(
                id: "\(idx)-\(clean)",
                word: clean,
                normalized: low,
                pos: pos,
                roleNote: note,
                grammarTopicId: topic
            ))
        }

        var patterns: [SentenceGrammarPattern] = []
        let joined = " \(cleanSeq.joined(separator: " ")) "

        if cleanSeq.contains("if") && (cleanSeq.contains("will") || cleanSeq.contains("would")) {
            patterns.append(SentenceGrammarPattern(
                id: "conditional",
                title: "Conditional Clause (if + will/would)",
                explanation: "Pairs an 'if' condition clause with a result clause using will (1st) or would (2nd).",
                grammarTopicId: "B1-U03-T01"
            ))
        }
        if zip(cleanSeq, cleanSeq.dropFirst()).contains(where: { auxiliaries.contains($0.0) && $0.1.hasSuffix("ing") }) {
            patterns.append(SentenceGrammarPattern(
                id: "continuous",
                title: "Continuous Aspect (be + V-ing)",
                explanation: "Combines a form of 'be' with a present participle to express an ongoing action.",
                grammarTopicId: "A1-U05-T01"
            ))
        }
        if cleanSeq.contains(where: { $0 == "have" || $0 == "has" || $0 == "had" }) &&
            cleanSeq.contains(where: { $0.hasSuffix("ed") || $0 == "been" || $0 == "gone" || $0 == "seen" || $0 == "done" }) {
            patterns.append(SentenceGrammarPattern(
                id: "perfect",
                title: "Perfect Aspect (have/has/had + V3)",
                explanation: "Links an earlier action or experience to a reference time using 'have' + past participle.",
                grammarTopicId: "A2-U06-T01"
            ))
        }
        if cleanSeq.contains(where: { modals.contains($0) }) {
            patterns.append(SentenceGrammarPattern(
                id: "modal_vp",
                title: "Modal Verb Phrase (modal + bare infinitive)",
                explanation: "Modal verbs are followed directly by the base verb without 'to' or '-s'.",
                grammarTopicId: "A2-U03-T01"
            ))
        }
        if joined.contains(" to ") && !tokens.isEmpty {
            patterns.append(SentenceGrammarPattern(
                id: "prep_or_inf",
                title: "Direction / Infinitive 'to'",
                explanation: "'To' marks a destination/recipient before nouns or introduces an infinitive verb.",
                grammarTopicId: "A1-U04-T01"
            ))
        }

        return (tokens, patterns)
    }
}
