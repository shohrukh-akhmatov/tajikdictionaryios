import Foundation

enum FsrsRating: Int, Sendable {
    case again = 1
    case hard = 2
    case good = 3
    case easy = 4
}

enum VocabState: String, Codable, Sendable {
    case new = "NEW"
    case learning = "LEARNING"
    case review = "REVIEW"
    case relearning = "RELEARNING"
    case known = "KNOWN"
    case suspended = "SUSPENDED"
}

enum LearningSkill: String, Sendable {
    case recognition
    case meaningRecall
    case context
    case production
    case listening
}

enum ConfidenceLevel: String, CaseIterable, Sendable {
    case certain
    case unsure
    case guessed
}

struct ReviewContext: Sendable {
    let skill: LearningSkill
    let confidence: ConfidenceLevel?
    let isCollocation: Bool
    let isFormPrompt: Bool
    let grantsIndependentSkillEvidence: Bool

    init(skill: LearningSkill = .recognition, confidence: ConfidenceLevel? = nil, isCollocation: Bool = false, isFormPrompt: Bool = false,
         grantsIndependentSkillEvidence: Bool = true) {
        self.skill = skill
        self.confidence = confidence
        self.isCollocation = isCollocation
        self.isFormPrompt = isFormPrompt
        self.grantsIndependentSkillEvidence = grantsIndependentSkillEvidence
    }
}

struct FsrsState: Equatable, Sendable {
    var stabilityDays: Double = 0.0
    var difficulty: Double = 5.0
    var reps: Int = 0
    var lapses: Int = 0
    var vocabState: VocabState = .new
    var recognitionReps: Int = 0
    var productionReps: Int = 0
    var contextReps: Int = 0
    var listeningReps: Int = 0
    var formReps: Int = 0
    var collocationReps: Int = 0
    var calibratedGuesses: Int = 0
    var overconfidentErrors: Int = 0
}

struct FsrsReviewResult: Equatable, Sendable {
    let state: FsrsState
    let intervalDays: Int
    let nextReviewAt: Date
    var overconfidentError: Bool = false
    var calibratedGuess: Bool = false
}

/// Deterministic FSRS v4.5 scheduler matching Android `FsrsScheduler.kt` and `shared/spec/fsrs_vectors.json`.
enum FsrsScheduler {
    static let version = "fsrs-4.5"
    static let daySeconds: TimeInterval = 86_400
    static let defaultRequestRetention = 0.9
    private static let factor = 19.0 / 81.0
    private static let decay = -0.5

    static let weights: [Double] = [
        0.4872, 1.4003, 3.7145, 13.8206, 5.1618, 1.2298, 0.8975, 0.031,
        1.6474, 0.1367, 1.0461, 2.1072, 0.0793, 0.3246, 1.587, 0.2272, 2.8755,
    ]

    private static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        max(lo, min(hi, x))
    }

    static func initStability(_ rating: FsrsRating) -> Double {
        max(0.1, weights[rating.rawValue - 1])
    }

    static func initDifficulty(_ rating: FsrsRating) -> Double {
        clamp(weights[4] - exp(weights[5] * Double(rating.rawValue - 1)) + 1.0, 1.0, 10.0)
    }

    static func ratingForGameOutcome(
        isCorrect: Bool,
        usedHintOrNearMiss: Bool,
        wasRetriedInRound: Bool,
        explicitOverride: FsrsRating? = nil
    ) -> FsrsRating {
        if let explicitOverride { return explicitOverride }
        if !isCorrect { return .again }
        if usedHintOrNearMiss || wasRetriedInRound { return .hard }
        return .good
    }

    static func retrievability(stabilityDays: Double, elapsedDays: Double) -> Double {
        if stabilityDays <= 0.0 { return 0.0 }
        if elapsedDays <= 0.0 { return 1.0 }
        return pow(1.0 + factor * elapsedDays / stabilityDays, decay)
    }

    static func nextInterval(_ stabilityDays: Double, requestRetention: Double = defaultRequestRetention) -> Int {
        let ivl = (stabilityDays / factor) * (pow(requestRetention, 1.0 / decay) - 1.0)
        return max(1, Int(ivl.rounded()))
    }

    private static func nextDifficulty(_ d: Double, rating: FsrsRating) -> Double {
        let nextD = d - weights[6] * Double(rating.rawValue - 3)
        let d4 = initDifficulty(.easy)
        return clamp(weights[7] * d4 + (1.0 - weights[7]) * nextD, 1.0, 10.0)
    }

    private static func nextRecallStability(d: Double, s: Double, r: Double, rating: FsrsRating) -> Double {
        let hardPenalty = rating == .hard ? weights[15] : 1.0
        let easyBonus = rating == .easy ? weights[16] : 1.0
        return max(
            0.1,
            s * (
                exp(weights[8]) *
                (11.0 - d) *
                pow(s, -weights[9]) *
                (exp((1.0 - r) * weights[10]) - 1.0) *
                hardPenalty *
                easyBonus + 1.0
            )
        )
    }

    private static func nextForgetStability(d: Double, s: Double, r: Double) -> Double {
        max(
            0.1,
            weights[11] *
            pow(d, -weights[12]) *
            (pow(s + 1.0, weights[13]) - 1.0) *
            exp((1.0 - r) * weights[14])
        )
    }

    static func review(
        current: FsrsState,
        rating: FsrsRating,
        elapsedDays: Double,
        now: Date = .now,
        skill: LearningSkill,
        requestRetention: Double = defaultRequestRetention
    ) -> FsrsReviewResult {
        review(
            current: current,
            rating: rating,
            elapsedDays: elapsedDays,
            now: now,
            context: ReviewContext(skill: skill),
            requestRetention: requestRetention
        )
    }

    static func review(
        current: FsrsState,
        rating: FsrsRating,
        elapsedDays: Double,
        now: Date = .now,
        context: ReviewContext = ReviewContext(),
        requestRetention: Double = defaultRequestRetention
    ) -> FsrsReviewResult {
        var adjustedRating = rating
        var overconfident = false
        var guessedCorrectly = false

        if rating != .again && context.confidence == .guessed {
            adjustedRating = .hard
            guessedCorrectly = true
        }
        if rating == .again && context.confidence == .certain {
            overconfident = true
        }

        let s: Double
        let d: Double
        let reps: Int
        let lapses: Int
        let intervalDays: Int

        if current.reps == 0 && current.lapses == 0 {
            s = initStability(adjustedRating)
            d = initDifficulty(adjustedRating)
            reps = adjustedRating == .again ? 0 : 1
            lapses = adjustedRating == .again ? 1 : 0
            intervalDays = adjustedRating == .again ? 0 : nextInterval(s, requestRetention: requestRetention)
        } else {
            let r = retrievability(stabilityDays: current.stabilityDays, elapsedDays: elapsedDays)
            d = nextDifficulty(current.difficulty, rating: adjustedRating)
            if adjustedRating == .again {
                s = nextForgetStability(d: current.difficulty, s: current.stabilityDays, r: r)
                reps = current.reps
                lapses = current.lapses + 1
                intervalDays = 0
            } else {
                s = nextRecallStability(d: current.difficulty, s: current.stabilityDays, r: r, rating: adjustedRating)
                reps = current.reps + 1
                lapses = current.lapses
                intervalDays = nextInterval(s, requestRetention: requestRetention)
            }
        }

        let skill = context.skill
        // Scheduling an assisted correct answer is not independent skill evidence.
        let earnsSkillEvidence = adjustedRating != .again && context.grantsIndependentSkillEvidence
        let recReps = current.recognitionReps + (earnsSkillEvidence && (skill == .recognition || skill == .meaningRecall) ? 1 : 0)
        let prodReps = current.productionReps + (earnsSkillEvidence && skill == .production ? 1 : 0)
        let ctxReps = current.contextReps + (earnsSkillEvidence && skill == .context ? 1 : 0)
        let lstReps = current.listeningReps + (earnsSkillEvidence && skill == .listening ? 1 : 0)

        let frmReps = current.formReps + (earnsSkillEvidence && (context.isFormPrompt || skill == .production) ? 1 : 0)
        let colReps = current.collocationReps + (earnsSkillEvidence && (context.isCollocation || skill == .context) ? 1 : 0)
        let calGuesses = current.calibratedGuesses + (guessedCorrectly ? 1 : 0)
        let ocErrors = current.overconfidentErrors + (overconfident ? 1 : 0)

        let nextVocabState: VocabState
        if current.vocabState == .suspended {
            nextVocabState = .suspended
        } else if adjustedRating == .again {
            nextVocabState = current.reps > 0 ? .relearning : .learning
        } else if s >= 21.0 && (prodReps >= 1 || ctxReps >= 1)
                    && (context.grantsIndependentSkillEvidence || current.vocabState == .known) {
            nextVocabState = .known
        } else if s >= 4.0 && reps >= 2 {
            nextVocabState = .review
        } else {
            nextVocabState = .learning
        }

        let nextDate = intervalDays == 0 || overconfident
            ? now.addingTimeInterval(10 * 60)
            : now.addingTimeInterval(Double(intervalDays) * daySeconds)

        var result = FsrsReviewResult(
            state: FsrsState(
                stabilityDays: s,
                difficulty: d,
                reps: reps,
                lapses: lapses,
                vocabState: nextVocabState,
                recognitionReps: recReps,
                productionReps: prodReps,
                contextReps: ctxReps,
                listeningReps: lstReps,
                formReps: frmReps,
                collocationReps: colReps,
                calibratedGuesses: calGuesses,
                overconfidentErrors: ocErrors
            ),
            intervalDays: overconfident ? 0 : intervalDays,
            nextReviewAt: nextDate
        )
        result.overconfidentError = overconfident
        result.calibratedGuess = guessedCorrectly
        return result
    }

    static func fromLegacySm2(
        repetitions: Int,
        intervalDays: Int,
        easeFactor: Double,
        lapses: Int,
        stabilityDays: Double = 0.0
    ) -> FsrsState {
        let effStability: Double
        if stabilityDays > 0 { effStability = stabilityDays }
        else if intervalDays > 0 { effStability = Double(intervalDays) }
        else if repetitions > 0 { effStability = 1.5 }
        else { effStability = 0.0 }

        let mappedDiff = clamp(10.0 - ((easeFactor - 1.3) / (2.8 - 1.3)) * 8.0, 1.0, 10.0)
        let vocabState: VocabState
        if repetitions == 0 && lapses == 0 { vocabState = .new }
        else if lapses > 0 && effStability < 4.0 { vocabState = .relearning }
        else if effStability >= 4.0 { vocabState = .review }
        else { vocabState = .learning }

        return FsrsState(
            stabilityDays: effStability,
            difficulty: mappedDiff,
            reps: repetitions,
            lapses: lapses,
            vocabState: vocabState,
            recognitionReps: repetitions
        )
    }
}
