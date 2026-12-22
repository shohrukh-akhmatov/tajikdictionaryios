import Foundation
import Observation

/// Canonical key identifying one Lookup-to-Use lesson.
/// Byte-exact UTF-8 equality ensures canonically equivalent but distinct IDs never collide.
struct LookupToUseLessonKey: Hashable, Codable, Sendable {
    let direction: String
    let sense: String
    let lessonVersion: String
    let phraseID: String

    var isValid: Bool {
        Self.isValidToken(direction)
            && Self.isValidToken(sense)
            && Self.isValidToken(lessonVersion)
            && Self.isValidToken(phraseID)
    }

    func exactEquals(_ other: Self) -> Bool {
        isValid && other.isValid
            && direction.utf8.elementsEqual(other.direction.utf8)
            && sense.utf8.elementsEqual(other.sense.utf8)
            && lessonVersion.utf8.elementsEqual(other.lessonVersion.utf8)
            && phraseID.utf8.elementsEqual(other.phraseID.utf8)
    }

    private static func isValidToken(_ value: String) -> Bool {
        guard !value.utf8.isEmpty, value.utf8.count <= 256, !value.utf8.contains(0) else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Release/editorial manifest gating admission of a Lookup-to-Use lesson.
struct LookupToUseManifest: Equatable, Codable, Sendable {
    let active: Bool
    let state: String
    let releaseAuthority: Bool
    let key: LookupToUseLessonKey
    let day7DelayDays: Int
    let day7PreAttemptHints: Bool
    let draftSHA256: String
}

/// Lesson prompt and grading content. Never bundled as unapproved synthetic data in production.
struct LookupToUseLessonContent: Equatable, Codable, Sendable {
    let key: LookupToUseLessonKey
    let prompt: String
    let hintText: String?
    let acceptedVariants: [String]
    let modelAnswer: String
    let conciseCorrectFeedback: String
    let conciseRetryFeedback: String
}

/// Lesson admitted either for production (strict editorial HOLD cleared)
/// or explicitly for preview/test injection (`isPreview == true`).
struct LookupToUseAdmittedLesson: Equatable, Sendable {
    let manifest: LookupToUseManifest
    let content: LookupToUseLessonContent
    let isPreview: Bool
}

/// Preview-only manifest wrapper produced exclusively by `LookupToUseLoader.admitForPreview(_:)`.
struct LookupToUsePreviewManifest: Equatable, Sendable {
    let manifest: LookupToUseManifest
    let isPreview: Bool

    fileprivate init(manifest: LookupToUseManifest) {
        self.manifest = manifest
        self.isPreview = true
    }
}

enum LookupToUseAdmissionError: Error, Equatable, Sendable {
    case inactive
    case unapprovedState(String)
    case missingReleaseAuthority
    case invalidDay7Delay(Int)
    case day7PreAttemptHintsEnabled
    case invalidKey
    case invalidDraftSHA256
    case keyMismatch
    case emptyAcceptedVariants
    case emptyModelAnswer
}

/// Editorial HOLD admission gate for Lookup-to-Use lessons.
/// Production strictly rejects inactive, non-approved, `private_candidate`, unauthorized,
/// or misconfigured Day 7 transfer manifests.
enum LookupToUseLoader {
    static let approvedState = "approved"
    static let privateCandidateState = "private_candidate"
    static let requiredDay7DelayDays = 7
    static let day7DelaySeconds: TimeInterval = 7 * 86_400

    static func admitForProduction(_ manifest: LookupToUseManifest) -> Result<LookupToUseManifest, LookupToUseAdmissionError> {
        guard manifest.active else {
            return .failure(.inactive)
        }
        guard manifest.state.utf8.elementsEqual(approvedState.utf8) else {
            return .failure(.unapprovedState(manifest.state))
        }
        guard manifest.releaseAuthority else {
            return .failure(.missingReleaseAuthority)
        }
        guard manifest.day7DelayDays == requiredDay7DelayDays else {
            return .failure(.invalidDay7Delay(manifest.day7DelayDays))
        }
        guard !manifest.day7PreAttemptHints else {
            return .failure(.day7PreAttemptHintsEnabled)
        }
        guard manifest.key.isValid else {
            return .failure(.invalidKey)
        }
        guard isValidSHA256(manifest.draftSHA256) else {
            return .failure(.invalidDraftSHA256)
        }
        return .success(manifest)
    }

    static func admitForProduction(
        _ manifest: LookupToUseManifest,
        content: LookupToUseLessonContent
    ) -> Result<LookupToUseAdmittedLesson, LookupToUseAdmissionError> {
        switch admitForProduction(manifest) {
        case .failure(let error):
            return .failure(error)
        case .success(let approvedManifest):
            if let contentError = validateContent(content, expectedKey: approvedManifest.key) {
                return .failure(contentError)
            }
            return .success(
                LookupToUseAdmittedLesson(
                    manifest: approvedManifest,
                    content: content,
                    isPreview: false
                )
            )
        }
    }

    /// Explicit preview/test seam only. Always marks the admitted result with `isPreview = true`.
    static func admitForPreview(_ manifest: LookupToUseManifest) -> LookupToUsePreviewManifest {
        LookupToUsePreviewManifest(manifest: manifest)
    }

    /// Explicit preview/test seam only. Always returns `isPreview = true` so the UI must badge it.
    static func admitForPreview(
        _ manifest: LookupToUseManifest,
        content: LookupToUseLessonContent
    ) -> Result<LookupToUseAdmittedLesson, LookupToUseAdmissionError> {
        guard manifest.key.isValid else {
            return .failure(.invalidKey)
        }
        if let contentError = validateContent(content, expectedKey: manifest.key) {
            return .failure(contentError)
        }
        return .success(
            LookupToUseAdmittedLesson(
                manifest: manifest,
                content: content,
                isPreview: true
            )
        )
    }

    private static func validateContent(
        _ content: LookupToUseLessonContent,
        expectedKey: LookupToUseLessonKey
    ) -> LookupToUseAdmissionError? {
        guard content.key.exactEquals(expectedKey) else {
            return .keyMismatch
        }
        let nonEmptyVariants = content.acceptedVariants.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmptyVariants.isEmpty else {
            return .emptyAcceptedVariants
        }
        guard !content.modelAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .emptyModelAnswer
        }
        return nil
    }

    private static func isValidSHA256(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66)
        }
    }
}

/// Exact learner/store ownership pair (byte-exact UTF-8 equality).
struct LookupToUseOwnerScope: Hashable, Codable, Sendable {
    let ownerID: String
    let storeIncarnation: String

    var isValid: Bool {
        Self.isValidToken(ownerID) && Self.isValidToken(storeIncarnation)
    }

    func exactMatches(_ other: Self) -> Bool {
        isValid && other.isValid
            && ownerID.utf8.elementsEqual(other.ownerID.utf8)
            && storeIncarnation.utf8.elementsEqual(other.storeIncarnation.utf8)
    }

    private static func isValidToken(_ value: String) -> Bool {
        guard !value.utf8.isEmpty, value.utf8.count <= 256, !value.utf8.contains(0) else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Confirmed Save & Learn receipt required before Today may open a Lookup-to-Use card.
struct LookupToUseSaveReceipt: Equatable, Codable, Sendable {
    let ownerID: String
    let storeIncarnation: String
    let lessonKey: LookupToUseLessonKey
    let confirmed: Bool
    let confirmedAt: Date

    var scope: LookupToUseOwnerScope {
        LookupToUseOwnerScope(ownerID: ownerID, storeIncarnation: storeIncarnation)
    }
}

/// Immutable persisted attempt record for either the initial guided exposure
/// (`isDay7Transfer == false`) or the Day 7 unaided transfer (`isDay7Transfer == true`).
struct LookupToUseAttemptRecord: Equatable, Codable, Sendable {
    let ownerID: String
    let storeIncarnation: String
    let lessonKey: LookupToUseLessonKey
    let responseText: String
    let submittedAt: Date
    let isDay7Transfer: Bool
    let hintsShownBeforeAttempt: Bool
    let matchedVariant: String?

    var scope: LookupToUseOwnerScope {
        LookupToUseOwnerScope(ownerID: ownerID, storeIncarnation: storeIncarnation)
    }

    var isAcceptedMatch: Bool {
        matchedVariant != nil
    }
}

/// Distinct Day 7 unaided transfer schedule derived strictly from the confirmed first attempt.
struct LookupToUseDay7Schedule: Equatable, Codable, Sendable {
    let ownerID: String
    let storeIncarnation: String
    let lessonKey: LookupToUseLessonKey
    let firstAttemptAt: Date
    let dueAt: Date
    let preAttemptHints: Bool

    static func make(from firstAttempt: LookupToUseAttemptRecord) -> LookupToUseDay7Schedule {
        LookupToUseDay7Schedule(
            ownerID: firstAttempt.ownerID,
            storeIncarnation: firstAttempt.storeIncarnation,
            lessonKey: firstAttempt.lessonKey,
            firstAttemptAt: firstAttempt.submittedAt,
            dueAt: firstAttempt.submittedAt.addingTimeInterval(LookupToUseLoader.day7DelaySeconds),
            preAttemptHints: false
        )
    }

    func matches(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> Bool {
        let scheduleScope = LookupToUseOwnerScope(ownerID: ownerID, storeIncarnation: storeIncarnation)
        return scheduleScope.exactMatches(owner) && self.lessonKey.exactEquals(lessonKey)
    }
}

struct LookupToUseEvaluation: Equatable, Sendable {
    let matchedVariant: String?
    let feedback: String

    var isMatch: Bool { matchedVariant != nil }
}

enum LookupToUsePersistAck: Equatable, Sendable {
    case confirmed
    case alreadyRecorded(LookupToUseAttemptRecord)
    case failed(String)
    case unconfirmed
}

/// Injectable persistence port enforcing immutable first attempt and distinct Day 7 transfer storage.
protocol LookupToUsePersistencePort: AnyObject {
    func loadFirstAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord?
    func loadDay7Schedule(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseDay7Schedule?
    func loadDay7TransferAttempt(owner: LookupToUseOwnerScope, lessonKey: LookupToUseLessonKey) -> LookupToUseAttemptRecord?
    func persistFirstAttempt(_ record: LookupToUseAttemptRecord, day7Schedule: LookupToUseDay7Schedule) -> LookupToUsePersistAck
    func persistDay7TransferAttempt(_ record: LookupToUseAttemptRecord) -> LookupToUsePersistAck
}

enum LookupToUseSessionPhase: Equatable, Sendable {
    case blocked(reason: String)
    case offered
    case activeFirstAttempt
    case awaitingDay7(schedule: LookupToUseDay7Schedule, firstAttempt: LookupToUseAttemptRecord, feedback: String)
    case activeDay7Transfer(schedule: LookupToUseDay7Schedule, firstAttempt: LookupToUseAttemptRecord)
    case completed(firstAttempt: LookupToUseAttemptRecord, day7Attempt: LookupToUseAttemptRecord, feedback: String)
    case deferredLater
    case skipped
    case persistUnconfirmed(message: String)
}

/// Owner-scoped, immutable-first-attempt state machine for LU-01–05 Save & Learn -> Today sessions.
@Observable
@MainActor
final class LookupToUseSessionController {
    let lesson: LookupToUseAdmittedLesson
    let receipt: LookupToUseSaveReceipt

    private var committing = false
    private let persistence: any LookupToUsePersistencePort
    private let currentOwnerProvider: () -> LookupToUseOwnerScope?
    private let nowProvider: () -> Date

    private(set) var phase: LookupToUseSessionPhase = .blocked(reason: "unverified_owner")
    private(set) var firstAttemptRecord: LookupToUseAttemptRecord?
    private(set) var day7Schedule: LookupToUseDay7Schedule?
    private(set) var day7TransferRecord: LookupToUseAttemptRecord?
    private(set) var lastFeedback: String?
    private(set) var hintsShownBeforeCurrentAttempt: Bool = false
    private(set) var firstAttemptCreditCount: Int = 0
    private(set) var day7TransferCreditCount: Int = 0

    var isPreview: Bool { lesson.isPreview }

    /// Model answer must never be exposed during the learner's first attempt or Day 7 attempt.
    var visibleDuringFirstAttempt: Bool { false }

    var isModelAnswerVisible: Bool {
        switch phase {
        case .awaitingDay7, .completed:
            return true
        case .blocked, .offered, .activeFirstAttempt, .activeDay7Transfer,
             .deferredLater, .skipped, .persistUnconfirmed:
            return false
        }
    }

    var canRevealHint: Bool {
        guard canOpenCurrentCard else { return false }
        switch phase {
        case .activeFirstAttempt:
            guard let hint = lesson.content.hintText else { return false }
            return !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .activeDay7Transfer, .blocked, .offered, .awaitingDay7,
             .completed, .deferredLater, .skipped, .persistUnconfirmed:
            return false
        }
    }

    var canOpenCurrentCard: Bool {
        verifiedOwnerScope() != nil
    }

    init(
        lesson: LookupToUseAdmittedLesson,
        receipt: LookupToUseSaveReceipt,
        persistence: any LookupToUsePersistencePort,
        currentOwnerProvider: @escaping () -> LookupToUseOwnerScope?,
        nowProvider: @escaping () -> Date = { .now }
    ) {
        self.lesson = lesson
        self.receipt = receipt
        self.persistence = persistence
        self.currentOwnerProvider = currentOwnerProvider
        self.nowProvider = nowProvider
        refresh()
    }

    /// Re-verifies exact `(ownerID, storeIncarnation)` and loads durable records without mutating credit.
    func refresh() {
        guard let owner = verifiedOwnerScope() else {
            lastFeedback = nil
            firstAttemptRecord = nil
            day7Schedule = nil
            day7TransferRecord = nil
            hintsShownBeforeCurrentAttempt = false
            phase = .blocked(reason: "owner_or_receipt_unverified")
            return
        }

        let key = lesson.manifest.key
        guard let persistedFirst = persistence.loadFirstAttempt(owner: owner, lessonKey: key),
              persistedFirst.scope.exactMatches(owner),
              persistedFirst.lessonKey.exactEquals(key),
              !persistedFirst.isDay7Transfer else {
            lastFeedback = nil
            firstAttemptRecord = nil
            day7Schedule = nil
            day7TransferRecord = nil
            if case .blocked = phase {
                phase = .offered
            } else if case .awaitingDay7 = phase {
                phase = .offered
            } else if case .activeDay7Transfer = phase {
                phase = .offered
            } else if case .completed = phase {
                phase = .offered
            }
            return
        }

        firstAttemptRecord = persistedFirst
        let persistedSchedule = persistence.loadDay7Schedule(owner: owner, lessonKey: key)
        let validSchedule: LookupToUseDay7Schedule
        if let persistedSchedule,
           persistedSchedule.matches(owner: owner, lessonKey: key),
           !persistedSchedule.preAttemptHints,
           persistedSchedule == .make(from: persistedFirst) {
            validSchedule = persistedSchedule
        } else {
            validSchedule = LookupToUseDay7Schedule.make(from: persistedFirst)
        }
        day7Schedule = validSchedule

        if let persistedDay7 = persistence.loadDay7TransferAttempt(owner: owner, lessonKey: key),
           persistedDay7.scope.exactMatches(owner),
           persistedDay7.lessonKey.exactEquals(key),
           persistedDay7.isDay7Transfer, persistedDay7.submittedAt >= validSchedule.dueAt,
           !persistedDay7.hintsShownBeforeAttempt {
            day7TransferRecord = persistedDay7
            let eval = evaluate(persistedDay7.responseText)
            lastFeedback = eval.feedback
            hintsShownBeforeCurrentAttempt = false
            phase = .completed(firstAttempt: persistedFirst, day7Attempt: persistedDay7, feedback: eval.feedback)
            return
        }

        day7TransferRecord = nil
        hintsShownBeforeCurrentAttempt = false
        let eval = evaluate(persistedFirst.responseText)
        lastFeedback = eval.feedback
        if nowProvider() >= validSchedule.dueAt {
            lastFeedback = nil
            phase = .activeDay7Transfer(schedule: validSchedule, firstAttempt: persistedFirst)
        } else {
            phase = .awaitingDay7(schedule: validSchedule, firstAttempt: persistedFirst, feedback: eval.feedback)
        }
    }

    @discardableResult
    func start() -> Bool {
        guard let owner = verifiedOwnerScope() else {
            phase = .blocked(reason: "owner_or_receipt_unverified")
            return false
        }
        if let existingFirst = persistence.loadFirstAttempt(owner: owner, lessonKey: lesson.manifest.key),
           existingFirst.scope.exactMatches(owner),
           existingFirst.lessonKey.exactEquals(lesson.manifest.key) {
            refresh()
            return false
        }
        switch phase {
        case .offered, .deferredLater, .persistUnconfirmed:
            // A retry after a failed save is still the same attempt.
            phase = .activeFirstAttempt
            return true
        case .activeFirstAttempt, .activeDay7Transfer, .awaitingDay7, .completed, .skipped, .blocked:
            return false
        }
    }

    @discardableResult
    func deferLater() -> Bool {
        guard verifiedOwnerScope() != nil else {
            phase = .blocked(reason: "owner_or_receipt_unverified")
            return false
        }
        switch phase {
        case .offered, .activeFirstAttempt, .persistUnconfirmed:
            phase = .deferredLater
            return true
        case .awaitingDay7, .activeDay7Transfer, .completed, .deferredLater, .skipped, .blocked:
            return false
        }
    }

    @discardableResult
    func skip() -> Bool {
        guard verifiedOwnerScope() != nil else {
            phase = .blocked(reason: "owner_or_receipt_unverified")
            return false
        }
        switch phase {
        case .offered, .activeFirstAttempt, .deferredLater, .persistUnconfirmed:
            hintsShownBeforeCurrentAttempt = false
            phase = .skipped
            return true
        case .awaitingDay7, .activeDay7Transfer, .completed, .skipped, .blocked:
            return false
        }
    }

    @discardableResult
    func revealHint() -> String? {
        guard canRevealHint else { return nil }
        hintsShownBeforeCurrentAttempt = true
        return lesson.content.hintText
    }

    func evaluate(_ rawResponse: String) -> LookupToUseEvaluation {
        let normalizedResponse = Self.normalizeResponse(rawResponse)
        guard !normalizedResponse.isEmpty else {
            return LookupToUseEvaluation(matchedVariant: nil, feedback: lesson.content.conciseRetryFeedback)
        }
        for variant in lesson.content.acceptedVariants {
            if Self.normalizeResponse(variant) == normalizedResponse {
                return LookupToUseEvaluation(matchedVariant: variant, feedback: lesson.content.conciseCorrectFeedback)
            }
        }
        return LookupToUseEvaluation(matchedVariant: nil, feedback: lesson.content.conciseRetryFeedback)
    }

    @discardableResult
    func submitAttempt(_ rawResponse: String) -> LookupToUsePersistAck {
        guard !committing else { return .failed("commit_in_progress") }
        committing = true
        defer { committing = false }
        guard let owner = verifiedOwnerScope() else {
            lastFeedback = nil
            firstAttemptRecord = nil
            day7Schedule = nil
            day7TransferRecord = nil
            phase = .blocked(reason: "owner_or_receipt_unverified")
            return .failed("owner_or_receipt_unverified")
        }

        let trimmed = rawResponse.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failed("empty_response")
        }

        switch phase {
        case .activeDay7Transfer(let schedule, let firstAttempt):
            return submitDay7Transfer(
                trimmed: trimmed,
                owner: owner,
                schedule: schedule,
                firstAttempt: firstAttempt
            )

        case .persistUnconfirmed where day7Schedule != nil:
            refresh()
            guard case .activeDay7Transfer(let schedule, let first) = phase else { return .unconfirmed }
            return submitDay7Transfer(trimmed: trimmed, owner: owner, schedule: schedule, firstAttempt: first)
        case .activeFirstAttempt, .persistUnconfirmed:
            return submitFirstAttempt(trimmed: trimmed, owner: owner)

        case .awaitingDay7:
            if let existing = firstAttemptRecord {
                return .alreadyRecorded(existing)
            }
            return .failed("first_attempt_already_recorded")

        case .completed(_, let day7Attempt, _):
            return .alreadyRecorded(day7Attempt)

        case .blocked, .offered, .deferredLater, .skipped:
            return .failed("session_not_active")
        }
    }

    private func submitFirstAttempt(trimmed: String, owner: LookupToUseOwnerScope) -> LookupToUsePersistAck {
        let key = lesson.manifest.key
        if let existing = persistence.loadFirstAttempt(owner: owner, lessonKey: key),
           existing.scope.exactMatches(owner),
           existing.lessonKey.exactEquals(key) {
            refresh()
            return .alreadyRecorded(existing)
        }

        let evaluation = evaluate(trimmed)
        let submittedAt = nowProvider()
        let record = LookupToUseAttemptRecord(
            ownerID: owner.ownerID,
            storeIncarnation: owner.storeIncarnation,
            lessonKey: key,
            responseText: trimmed,
            submittedAt: submittedAt,
            isDay7Transfer: false,
            hintsShownBeforeAttempt: hintsShownBeforeCurrentAttempt,
            matchedVariant: evaluation.matchedVariant
        )
        let schedule = LookupToUseDay7Schedule.make(from: record)
        let ack = persistence.persistFirstAttempt(record, day7Schedule: schedule)

        guard verifiedOwnerScope()?.exactMatches(owner) == true else {
            refresh()
            return .unconfirmed
        }
        switch ack {
        case .confirmed:
            firstAttemptRecord = record
            day7Schedule = schedule
            lastFeedback = evaluation.feedback
            firstAttemptCreditCount += 1
            hintsShownBeforeCurrentAttempt = false
            phase = .awaitingDay7(schedule: schedule, firstAttempt: record, feedback: evaluation.feedback)
        case .alreadyRecorded(let existing):
            if existing.scope.exactMatches(owner), existing.lessonKey.exactEquals(key) {
                refresh()
            } else {
                phase = .blocked(reason: "owner_mismatch_on_ack")
            }
        case .failed(let reason):
            phase = .persistUnconfirmed(message: reason)
        case .unconfirmed:
            phase = .persistUnconfirmed(message: "unconfirmed")
        }
        return ack
    }

    private func submitDay7Transfer(
        trimmed: String,
        owner: LookupToUseOwnerScope,
        schedule: LookupToUseDay7Schedule,
        firstAttempt: LookupToUseAttemptRecord
    ) -> LookupToUsePersistAck {
        let key = lesson.manifest.key
        guard firstAttempt.scope.exactMatches(owner),
              schedule.matches(owner: owner, lessonKey: key),
              !schedule.preAttemptHints else {
            phase = .blocked(reason: "day7_scope_mismatch")
            return .failed("day7_scope_mismatch")
        }
        let submittedAt = nowProvider()
        guard submittedAt >= schedule.dueAt else {
            return .failed("day7_not_due")
        }
        if let existingDay7 = persistence.loadDay7TransferAttempt(owner: owner, lessonKey: key),
           existingDay7.scope.exactMatches(owner),
           existingDay7.lessonKey.exactEquals(key),
           existingDay7.isDay7Transfer {
            refresh()
            return .alreadyRecorded(existingDay7)
        }

        let evaluation = evaluate(trimmed)
        let record = LookupToUseAttemptRecord(
            ownerID: owner.ownerID,
            storeIncarnation: owner.storeIncarnation,
            lessonKey: key,
            responseText: trimmed,
            submittedAt: submittedAt,
            isDay7Transfer: true,
            hintsShownBeforeAttempt: false,
            matchedVariant: evaluation.matchedVariant
        )
        let ack = persistence.persistDay7TransferAttempt(record)

        guard verifiedOwnerScope()?.exactMatches(owner) == true else {
            refresh()
            return .unconfirmed
        }
        switch ack {
        case .confirmed:
            day7TransferRecord = record
            lastFeedback = evaluation.feedback
            day7TransferCreditCount += 1
            hintsShownBeforeCurrentAttempt = false
            phase = .completed(firstAttempt: firstAttempt, day7Attempt: record, feedback: evaluation.feedback)
        case .alreadyRecorded(let existing):
            if existing.scope.exactMatches(owner), existing.lessonKey.exactEquals(key), existing.isDay7Transfer {
                refresh()
            } else {
                phase = .blocked(reason: "owner_mismatch_on_day7_ack")
            }
        case .failed(let reason):
            phase = .persistUnconfirmed(message: reason)
        case .unconfirmed:
            phase = .persistUnconfirmed(message: "unconfirmed")
        }
        return ack
    }

    private func verifiedOwnerScope() -> LookupToUseOwnerScope? {
        guard receipt.confirmed,
              receipt.lessonKey.exactEquals(lesson.manifest.key),
              let current = currentOwnerProvider(),
              receipt.scope.exactMatches(current) else {
            return nil
        }
        return current
    }

    private static func normalizeResponse(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }
}
