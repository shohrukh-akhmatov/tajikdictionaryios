import Foundation

/// LU-04 seven-day delayed transfer domain model.
/// Uses already vetted durable first-attempt evidence and an externally reviewed
/// unseen transfer prompt. Never mutates original evidence, grants XP/streaks/mastery/audio
/// credit, writes FSRS state, or activates Debug content in Release builds.
struct DelayedTransfer: Codable, Equatable, Sendable {
    static let sevenDaysMs: Int64 = 604_800_000
    static let responseLimit = 2_000

    struct Scope: Codable, Equatable, Hashable, Sendable {
        let profileID: String
        let requestID: String
        let revision: String

        init(profileID: String, requestID: String, revision: String) {
            self.profileID = profileID
            self.requestID = requestID
            self.revision = revision
        }

        init(_ firstResponseScope: TodayFirstResponseScope) {
            self.profileID = firstResponseScope.profileID
            self.requestID = firstResponseScope.candidateID
            self.revision = firstResponseScope.revision
        }

        var firstResponseScope: TodayFirstResponseScope {
            TodayFirstResponseScope(profileID: profileID, candidateID: requestID, revision: revision)
        }

        var valid: Bool {
            [profileID, requestID, revision].allSatisfy { DelayedTransfer.nonblank($0) }
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.profileID.utf8.elementsEqual(rhs.profileID.utf8)
                && lhs.requestID.utf8.elementsEqual(rhs.requestID.utf8)
                && lhs.revision.utf8.elementsEqual(rhs.revision.utf8)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(Data(profileID.utf8))
            hasher.combine(Data(requestID.utf8))
            hasher.combine(Data(revision.utf8))
        }
    }

    struct VettedFirst: Codable, Equatable, Sendable {
        let scope: Scope
        let attemptID: String
        let originalContextID: String
        let submittedAtMs: Int64

        init(scope: Scope, attemptID: String, originalContextID: String, submittedAtMs: Int64) {
            self.scope = scope
            self.attemptID = attemptID
            self.originalContextID = originalContextID
            self.submittedAtMs = submittedAtMs
        }

        /// Bridges Packet 2's saved durable `TodayFirstAttempt` into a qualifying D7 input.
        /// Returns `nil` when the original attempt is blank, over-limit, or has a non-positive timestamp.
        static func fromSavedFirstAttempt(
            _ attempt: TodayFirstAttempt,
            scope: TodayFirstResponseScope,
            originalContextID: String,
            attemptID: String? = nil
        ) -> VettedFirst? {
            guard attempt.isValid,
                  DelayedTransfer.nonblank(attempt.text),
                  attempt.text.utf16.count <= DelayedTransfer.responseLimit,
                  attempt.submittedAt.timeIntervalSince1970.isFinite else {
                return nil
            }
            let ms = DelayedTransfer.epochMs(for: attempt.submittedAt)
            guard ms > 0 else { return nil }
            let resolvedAttemptID = attemptID ?? "first-\(ms)"
            let transferScope = Scope(scope)
            guard transferScope.valid,
                  DelayedTransfer.nonblank(resolvedAttemptID),
                  DelayedTransfer.nonblank(originalContextID) else {
                return nil
            }
            return VettedFirst(
                scope: transferScope,
                attemptID: resolvedAttemptID,
                originalContextID: originalContextID,
                submittedAtMs: ms
            )
        }
    }

    struct VettedProbe: Codable, Equatable, Sendable {
        let scope: Scope
        let unseenContextID: String
        let prompt: String
        let sameSkillAndUnseenReviewed: Bool
    }

    /// Read-before-commit representation for an eligible delayed transfer probe.
    /// Explicitly omits any original answer, target, hint, model, or feedback,
    /// and applies zero penalty when overdue.
    struct Presentation: Equatable, Sendable {
        let scope: Scope
        let transferPromptID: String
        let prompt: String
        let dueAtMs: Int64
        let isOverdue: Bool
        let penaltyApplied: Bool

        var hasAnyHintOrModelOrOriginalAnswer: Bool { false }
    }

    struct Evidence: Codable, Equatable, Sendable {
        let scope: Scope
        let firstAttemptID: String
        let probeContextID: String
        let originalResponse: String
        let submittedAtMs: Int64
    }

    /// Guided replay record stored separately from independent unaided delayed transfer evidence.
    struct GuidedReplay: Codable, Equatable, Sendable {
        let scope: Scope
        let probeContextID: String
        let response: String
        let recordedAtMs: Int64
        let isIndependentEvidence: Bool

        init(scope: Scope, probeContextID: String, response: String, recordedAtMs: Int64) {
            self.scope = scope
            self.probeContextID = probeContextID
            self.response = response
            self.recordedAtMs = recordedAtMs
            self.isIndependentEvidence = false
        }
    }

    let first: VettedFirst
    let probe: VettedProbe
    let dueAtMs: Int64
    private(set) var evidence: Evidence?
    private(set) var guidedReplays: [GuidedReplay]

    private init(
        first: VettedFirst,
        probe: VettedProbe,
        dueAtMs: Int64,
        evidence: Evidence?,
        guidedReplays: [GuidedReplay]
    ) {
        self.first = first
        self.probe = probe
        self.dueAtMs = dueAtMs
        self.evidence = evidence
        self.guidedReplays = guidedReplays
    }

    static func create(first: VettedFirst, probe: VettedProbe) -> Self? {
        let (due, overflow) = first.submittedAtMs.addingReportingOverflow(sevenDaysMs)
        guard !overflow, first.submittedAtMs > 0, first.scope.valid, first.scope == probe.scope,
              nonblank(first.attemptID), nonblank(first.originalContextID), nonblank(probe.unseenContextID),
              nonblank(probe.prompt), probe.sameSkillAndUnseenReviewed,
              !first.originalContextID.utf8.elementsEqual(probe.unseenContextID.utf8) else { return nil }
        return Self(first: first, probe: probe, dueAtMs: due, evidence: nil, guidedReplays: [])
    }

    /// Validates all persisted invariants on decode so tampered or corrupt storage payloads fail closed.
    var isConsistent: Bool {
        let (expectedDue, overflow) = first.submittedAtMs.addingReportingOverflow(Self.sevenDaysMs)
        guard !overflow,
              dueAtMs == expectedDue,
              first.submittedAtMs > 0,
              first.scope.valid,
              first.scope == probe.scope,
              Self.nonblank(first.attemptID),
              Self.nonblank(first.originalContextID),
              Self.nonblank(probe.unseenContextID),
              Self.nonblank(probe.prompt),
              probe.sameSkillAndUnseenReviewed,
              !first.originalContextID.utf8.elementsEqual(probe.unseenContextID.utf8) else {
            return false
        }
        if let evidence {
            guard evidence.scope == first.scope,
                  evidence.firstAttemptID.utf8.elementsEqual(first.attemptID.utf8),
                  evidence.probeContextID.utf8.elementsEqual(probe.unseenContextID.utf8),
                  evidence.submittedAtMs >= dueAtMs,
                  Self.nonblank(evidence.originalResponse),
                  evidence.originalResponse.utf16.count <= Self.responseLimit else {
                return false
            }
        }
        for replay in guidedReplays {
            guard !replay.isIndependentEvidence,
                  replay.scope == first.scope,
                  replay.probeContextID.utf8.elementsEqual(probe.unseenContextID.utf8),
                  replay.recordedAtMs >= dueAtMs,
                  Self.nonblank(replay.response),
                  replay.response.utf16.count <= Self.responseLimit else {
                return false
            }
        }
        return true
    }

    var isCompleted: Bool { evidence != nil }

    func isCompleted(currentScope: Scope) -> Bool {
        currentScope == first.scope && evidence != nil
    }

    func presentation(currentScope: Scope, nowMs: Int64) -> Presentation? {
        guard currentScope == first.scope, nowMs >= dueAtMs, evidence == nil else { return nil }
        return Presentation(
            scope: first.scope,
            transferPromptID: probe.unseenContextID,
            prompt: probe.prompt,
            dueAtMs: dueAtMs,
            isOverdue: nowMs > dueAtMs,
            penaltyApplied: false
        )
    }

    func prompt(currentScope: Scope, nowMs: Int64) -> String? {
        presentation(currentScope: currentScope, nowMs: nowMs)?.prompt
    }

    /// First-wins when reduced against latest state. Caller must serialize/atomically
    /// commit the transition before acknowledging; a stale copy is not authority.
    /// Guided attempts (`wasUnaided == false`) are tracked separately in `guidedReplays`
    /// and never populate independent `evidence`.
    func submit(currentScope: Scope, nowMs: Int64, response: String, wasUnaided: Bool) -> Self {
        guard wasUnaided else {
            return recordGuidedReplay(currentScope: currentScope, nowMs: nowMs, response: response)
        }
        guard prompt(currentScope: currentScope, nowMs: nowMs) != nil,
              response.utf16.count <= Self.responseLimit,
              Self.nonblank(response) else {
            return self
        }
        return Self(
            first: first,
            probe: probe,
            dueAtMs: dueAtMs,
            evidence: Evidence(
                scope: first.scope,
                firstAttemptID: first.attemptID,
                probeContextID: probe.unseenContextID,
                originalResponse: response,
                submittedAtMs: nowMs
            ),
            guidedReplays: guidedReplays
        )
    }

    /// Records a guided replay separately from independent unaided delayed transfer evidence.
    /// Never modifies `evidence` and never reopens an already completed transfer.
    func recordGuidedReplay(currentScope: Scope, nowMs: Int64, response: String) -> Self {
        guard currentScope == first.scope,
              evidence != nil || nowMs >= dueAtMs,
              response.utf16.count <= Self.responseLimit,
              Self.nonblank(response) else {
            return self
        }
        let replay = GuidedReplay(
            scope: first.scope,
            probeContextID: probe.unseenContextID,
            response: response,
            recordedAtMs: max(nowMs, dueAtMs)
        )
        return Self(
            first: first,
            probe: probe,
            dueAtMs: dueAtMs,
            evidence: evidence,
            guidedReplays: guidedReplays + [replay]
        )
    }

    func committed(currentScope: Scope) -> Evidence? {
        currentScope == first.scope ? evidence : nil
    }

    func recordedGuidedReplays(currentScope: Scope) -> [GuidedReplay] {
        currentScope == first.scope ? guidedReplays : []
    }

    static func epochMs(for date: Date) -> Int64 {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else { return 0 }
        let scaled = (seconds * 1000.0).rounded()
        guard scaled >= Double(Int64.min), scaled <= Double(Int64.max) else { return 0 }
        return Int64(scaled)
    }

    static func nonblank(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x0085, 0x00A0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
                return false
            default:
                return true
            }
        }
    }
}

/// Result of restoring a durable seven-day delayed transfer record from local storage.
enum DelayedTransferLoadState: Equatable, Sendable {
    case empty
    case scheduled(DelayedTransfer)
    case corrupt
    case unauthorized
}

/// Reasons D7 schedule creation can fail closed.
enum DelayedTransferScheduleFailure: Equatable, Sendable {
    case unauthorizedOrStaleToken
    case nonQualifyingOrInvalidInput
    case noSavedFirstAttempt
    case corruptExistingRecord
    case writeFailed
    case writeCancelled
    case duplicateInFlight
    case postWriteAuthorizationLost
}

/// Outcome of deduplicated D7 schedule creation from a qualifying first response.
enum DelayedTransferScheduleOutcome: Equatable, Sendable {
    case created(DelayedTransfer)
    case alreadyScheduled(DelayedTransfer)
    case rejected(DelayedTransferScheduleFailure)
}

/// Reasons committing a D7 transfer response or guided replay can fail closed.
enum DelayedTransferCommitFailure: Equatable, Sendable {
    case unauthorizedOrStaleToken
    case notScheduled
    case notYetDue
    case notUnaided
    case blankInput
    case overLimit
    case alreadyCommitted
    case corruptExistingRecord
    case writeFailed
    case writeCancelled
    case duplicateInFlight
    case postWriteAuthorizationLost
}

/// Outcome of committing an independent unaided D7 delayed transfer response.
enum DelayedTransferCommitOutcome: Equatable, Sendable {
    case committed(DelayedTransfer)
    case rejected(DelayedTransferCommitFailure)
}

/// Outcome of recording a separate guided replay (not independent evidence).
enum DelayedTransferGuidedReplayOutcome: Equatable, Sendable {
    case recorded(DelayedTransfer)
    case rejected(DelayedTransferCommitFailure)
}
