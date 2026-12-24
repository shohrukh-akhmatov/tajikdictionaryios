import Foundation

/// Input modality and attempt context for a vocabulary recall or recognition event.
enum RecallAttemptMode: String, CaseIterable, Equatable, Hashable, Sendable {
    /// Learner typed the target word/phrase on the first attempt with no hints.
    case typedFirstAttemptUnaided
    /// Learner typed the answer after revealing any hint (category, context, form, or letter).
    case typedWithHint
    /// Learner assembled the answer from provided character/syllable tiles.
    case wordBuilder
    /// Learner retried typing after an earlier miss or answer reveal in the round.
    case typedRetry
    /// Learner selected from multiple-choice options.
    case multipleChoice
    /// Learner self-graded on a classic flip flashcard.
    case flashcardRecognition
}

/// Distinguishes unaided production recall from scaffolded production and recognition-only evidence.
enum RecallEvidenceKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case unaidedProduction
    case assistedProduction
    case recognitionOnly
}

/// Result of classifying a single recall or recognition attempt.
struct RecallEvidenceClassification: Equatable, Hashable, Sendable {
    let mode: RecallAttemptMode
    let kind: RecallEvidenceKind
    let countsAsUnaidedRecall: Bool

    init(mode: RecallAttemptMode, kind: RecallEvidenceKind) {
        self.mode = mode
        self.kind = kind
        self.countsAsUnaidedRecall = (kind == .unaidedProduction)
    }
}

/// Pure classifier separating unaided typed recall from assisted production and recognition.
enum RecallEvidenceClassifier {
    /// Classifies an attempt into recall evidence. Returns `nil` when input is blank.
    static func classify(
        mode: RecallAttemptMode,
        usedHint: Bool = false,
        isRetry: Bool = false,
        isBlankInput: Bool = false
    ) -> RecallEvidenceClassification? {
        guard !isBlankInput else { return nil }

        let kind: RecallEvidenceKind
        switch mode {
        case .multipleChoice, .flashcardRecognition:
            kind = .recognitionOnly
        case .typedWithHint, .wordBuilder, .typedRetry:
            kind = .assistedProduction
        case .typedFirstAttemptUnaided:
            kind = (usedHint || isRetry) ? .assistedProduction : .unaidedProduction
        }

        return RecallEvidenceClassification(mode: mode, kind: kind)
    }

    /// Returns `true` only when at least one recorded classification represents unaided production recall.
    static func canSatisfyUnaidedMastery(_ classifications: [RecallEvidenceClassification]) -> Bool {
        classifications.contains { $0.kind == .unaidedProduction }
    }
}
